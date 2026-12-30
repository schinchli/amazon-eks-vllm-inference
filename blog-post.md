# My GPU had memory to spare. vLLM still made 64 requests wait.

*I sent 320 concurrent requests to one `g5.2xlarge` on Amazon EKS, and a queue formed with the KV cache only 43% full. Here's the limit I hit, the math that predicts it, and the gotchas to fix before production.*

**Advanced (300)** | Amazon EKS, Generative AI, Technical How-to

Picture a restaurant with half its tables empty and 64 people waiting at the door. You'd have questions for the host.

That's what my GPU did. I put Qwen 3 1.7B behind vLLM on a single 24 GB GPU and kept adding requests. By my math, the memory had room for about 537 of them. vLLM ran 256 and told the rest to wait.

Most EKS inference guides stop when the pod turns Ready and one `curl` command works. I wanted to see what happens after that. Two things surprised me:

- **The queue had nothing to do with memory.** The KV cache, where vLLM keeps the context of every active request, read 43% while requests were waiting.
- **An idle GPU reported 94% memory use.** So if you autoscale on GPU memory, you're watching a number that barely moves.

You'll get the full build, the real numbers, and a one-line formula that tells you which limit *you'll* hit first.

## What we're building

You could wire up GPU nodes, autoscaling, and monitoring by hand. I didn't. The [inference-ready-cluster blueprint](https://github.com/awslabs/ai-on-eks/tree/main/infra/solutions/inference-ready-cluster) is a Terraform configuration for GPU and AWS Neuron inference on Amazon Elastic Kubernetes Service (Amazon EKS). It brings Karpenter, KubeRay, LeaderWorkerSet (LWS), Prometheus, and Grafana. A companion project, [ai-on-eks-charts](https://github.com/awslabs/ai-on-eks-charts), has ready-made Helm presets for models.

Why host a model yourself at all? Your prompts stay in your account, you pay for compute instead of tokens, and several models can share one platform. It suits private chat endpoints, batch jobs, and models too big for one node.

![Architecture of vLLM inference on Amazon EKS across four Availability Zones](images/amazon-eks-vllm-inference-architecture-1.png)
*Figure 1: Where every component runs.*

Here's a request's journey:

1. The client sends an OpenAI-compatible request through a port-forward. (In production, use a load balancer.)
2. The request reaches the vLLM pod.
3. vLLM generates tokens on a GPU node that Karpenter launched.
4. The response goes back, and Prometheus collects the metrics.

Two placement choices are worth copying:

- **Four Availability Zones, but GPU pods in one.** Four zones give Karpenter more places to look for a GPU. But traffic between zones adds latency and is billed in both directions, which hurts most when a model spans nodes.
- **Critical add-ons on a managed node group.** You don't want Karpenter running on a node that Karpenter can remove. That's sawing off the branch you're sitting on.

![Terraform, Argo CD, and model layers of the Amazon EKS build](images/amazon-eks-terraform-argocd-build-layers-2.png)
*Figure 2: Terraform, then Argo CD, then your model.*

## Before you start

- Terraform 1.11 or later, AWS CLI, `kubectl`, and Helm 3.12 or later
- An EC2 quota of at least 8 vCPUs for **Running On-Demand G and VT instances**

> **Heads up:** this costs real money while it runs, even when idle. The cleanup steps are at the end.

## Step 1: Build the cluster

The blueprint changes often, so pin the commit I tested:

```bash
git clone https://github.com/awslabs/ai-on-eks.git && cd ai-on-eks
git checkout ba8d15004386fbfa61ae01c6e0c5f01bd28069d0
cd infra/solutions/inference-ready-cluster
```

Replace the contents of `terraform/blueprint.tfvars`:

```hcl
name                             = "inference-prod"
region                           = "us-east-1"
eks_cluster_version              = "1.35"
availability_zones_count         = 4
enable_kuberay_operator          = true
enable_leader_worker_set         = true
enable_ai_ml_observability_stack = true
```

> **Keep `name` to 17 characters or fewer.** Mine had 18. More on that in the gotchas.

```bash
./install.sh
aws eks update-kubeconfig --region us-east-1 --name inference-prod
```

Fair warning: the script runs `terraform apply` in stages and never asks "are you sure?" These settings plan 154 resources. My [companion repository](https://github.com/schinchli/amazon-eks-vllm-inference) also turns on the S3 models bucket and the EFA plugin, which makes 166.

![Amazon EKS console with healthy cluster workloads](images/amazon-eks-cluster-workloads-3.png)
*Figure 3: Workloads after deployment.*

## Step 2: Add a GPU pool, then do the math

GPU nodes are expensive, so you don't want a random logging pod keeping one alive. The taint below keeps ordinary pods away. EKS adds the matching toleration to pods that request `nvidia.com/gpu`, so your model still gets in. Save this as `gpu-nodepool.yaml`:

```yaml
apiVersion: karpenter.sh/v1
kind: NodePool
metadata:
  name: gpu-inference-pool
spec:
  weight: 50 # preferred over the built-in gpu pool
  template:
    spec:
      nodeClassRef: {group: karpenter.k8s.aws, kind: EC2NodeClass, name: gpu}
      taints:
        - {key: nvidia.com/gpu, value: "true", effect: NoSchedule}
      requirements:
        - {key: karpenter.sh/capacity-type, operator: In, values: [on-demand, spot]}
        - {key: node.kubernetes.io/instance-type, operator: In, values: [g5.2xlarge, g5.4xlarge, g6e.2xlarge]}
        # On InsufficientInstanceCapacity, swap us-east-1b for another AZ from your VPC output
        - {key: topology.kubernetes.io/zone, operator: In, values: [us-east-1b]}
  limits: {cpu: 64, memory: 256Gi, nvidia.com/gpu: 4}
  disruption: {consolidationPolicy: WhenEmpty, consolidateAfter: 5m}
```

```bash
kubectl apply -f gpu-nodepool.yaml
```

Now, how many requests should fit? By default, vLLM claims 90% of GPU memory up front. After Step 3, `kubectl logs deploy/qwen3-1-7b-vllm` shows where it went. Here's mine, on a `g5.2xlarge` (NVIDIA A10G, 24 GB):

| What it measures | Value |
|---|---|
| Usable GPU memory | 22.06 GiB |
| vLLM budget (22.06 x 0.9) | 19.85 GiB |
| Model weights | 3.22 GiB |
| Peak activation | 0.6 GiB |
| KV cache | 16.03 GiB |
| KV cache token budget | 150,032 tokens |

That last row is the one to care about. Think of it as the number of seats in the restaurant.

Where does it come from? For this model, each token takes 112 KiB of cache: 28 layers x 8 key-value heads x 128 dimensions x 2 (key and value) x 2 bytes. To see how many requests fit, divide the budget by the tokens in each one, prompt plus output:

| Tokens per request | Requests that fit in the KV cache |
|---|---|
| 8,192 | 18 |
| 2,048 | 73 |
| 512 | 293 |

My test requests used 279 tokens each, so about 537 should fit. Hold that thought.

## Step 3: Deploy the model

```bash
helm repo add ai-on-eks https://awslabs.github.io/ai-on-eks-charts/
helm install qwen3-1-7b ai-on-eks/inference-charts --version 0.2.13 \
  -f https://raw.githubusercontent.com/awslabs/ai-on-eks-charts/190ee48165284620c57714246d162375059b8fed/charts/inference-charts/values-qwen3-1.7b-vllm.yaml
```

The preset uses the AWS Deep Learning Container for vLLM. Qwen 3 doesn't need a token. For gated models, first create a secret named `hf-token` with the key `token`.

Now go make a coffee. My pod took six minutes to become ready.

![Amazon EKS console with Karpenter GPU node and system nodes](images/amazon-eks-karpenter-gpu-node-4.png)
*Figure 4: Karpenter manages the GPU node.*

![Amazon EC2 console with the running g5.2xlarge GPU instance](images/amazon-ec2-g5-gpu-instance-karpenter-5.png)
*Figure 5: The same node in EC2.*

Once it's up, open a tunnel to it:

```bash
kubectl port-forward svc/qwen3-1-7b-vllm 8000:8000
```

Then say hello from a second terminal:

```bash
curl http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model": "Qwen/Qwen3-1.7B", "max_tokens": 512,
       "messages": [{"role": "user", "content": "What is a KV cache?"}]}'
```

It answers! This is where most guides take a bow. Let's break something instead.

## The load test: where it stops

I ran [`loadtest.py`](https://github.com/schinchli/amazon-eks-vllm-inference/blob/main/loadtest.py), a small Python streaming client, inside the vLLM pod. Each request asked for 256 output tokens:

| Concurrent requests | Median time to first token | Output tokens per second |
|---|---|---|
| 1 | 20 ms | 85 |
| 32 | 48 ms | 2,002 |
| 128 | 106 ms | 4,799 |
| 320 (256 running, 64 queued) | 396 ms | 5,237 |

Look at the last row. Room for about 537, but only 256 running and 64 in line. The unluckiest request waited 12 seconds for its first token.

![Prometheus graph of vLLM running and queued requests](images/vllm-prometheus-request-queue-6.png)
*Figure 6: Running requests (green) level off at 256, then the queue (blue) grows.*

### Limit one: a default you never set

So who's turning people away? A setting called `max_num_seqs`, the vLLM cap on requests running at once. It's the host at the door, with a strict guest limit and no interest in your empty tables.

The chart doesn't set it, so vLLM picks a default from the size of your GPU. In vLLM 0.10.2, the server uses 256 below 70 GiB of memory and 1,024 above it (except on the A100).

And that explains the half-empty cache. Even with all 256 slots busy, 279-token requests can fill only 48% of it (256 x 279 / 150,032). Prometheus showed 43% because it samples every 15 seconds and caught requests that were still generating. When I polled vLLM directly in a repeat run, the peak was 47%.

Here's the formula I promised:

> **Crossover = KV cache token budget / `max_num_seqs`**
>
> 150,032 / 256 = 586 tokens per request

If your requests are shorter than about 586 tokens, you hit the cap first. If they're longer, you run out of cache first. So a chatbot and a document summarizer can hit different limits on the very same GPU.

### Limit two: the kitchen

The obvious fix is to raise `max_num_seqs`, right? Not so fast. Seating more people doesn't make the kitchen cook faster.

Check the table again. Going from 128 to 320 requests is 2.5 times the load, and it bought me 9% more throughput. GPU utilization peaked at 92%. The tables were empty, but the kitchen was nearly flat out.

My guess is that a higher cap would shorten the queue and slow down everyone already being served. I didn't test that, so try it on your own workload before you trust me.

For this model and request size, I'd plan for about 128 concurrent requests per replica. You keep 92% of the throughput, and the slowest first token drops from 12 seconds to 218 ms (under 300 ms in every repeat run). I'd take that trade every time.

### So what does it cost?

At 5,237 tokens per second, one GPU produces about 18.85 million output tokens per hour. A `g5.2xlarge` costs about $1.212 per hour On-Demand in `us-east-1`. That's roughly **$0.06 per million output tokens** at sustained peak, or $0.07 at 128 concurrent requests.

Before you screenshot that for your boss: it's approximate, and it covers On-Demand GPU compute only. It leaves out the NAT gateway, EKS control plane, system nodes, and EBS. It also assumes the GPU never rests, and yours will.

## Monitoring: turn on the numbers that matter

You'd think a cluster with Prometheus built in would already be watching your model. At this commit, it isn't. vLLM and `dcgm-exporter` both publish metrics, and nobody collects them.

The fix is two small `PodMonitor` objects. This one covers vLLM. For the GPU one, select `app.kubernetes.io/name: dcgm-exporter` in the `monitoring` namespace, or copy it from the companion repository.

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata:
  name: vllm
  namespace: monitoring
  labels: {release: kube-prometheus-stack} # required
spec:
  namespaceSelector: {matchNames: [default]}
  selector:
    matchLabels: {app.kubernetes.io/component: qwen3-1-7b-vllm}
  podMetricsEndpoints: [{port: http, path: /metrics}]
```

Check that both exist:

```bash
kubectl get podmonitor -n monitoring
```

Can't CloudWatch do this? Only partly. Without an agent, it shows instance CPU, but not GPU or memory.

### Node (hardware) metrics

| Metric | Prometheus source |
|---|---|
| GPUUtilization | `DCGM_FI_DEV_GPU_UTIL` |
| GPUMemoryUtilization | `DCGM_FI_DEV_FB_USED`, `DCGM_FI_DEV_FB_FREE` |
| CPUUtilization | `node_cpu_seconds_total` |
| MemoryUtilization | `node_memory_MemAvailable_bytes` |
| DiskUtilization | `node_filesystem_avail_bytes` |

### Inference (request) metrics

| Metric | Prometheus source |
|---|---|
| Requests per second | `rate(vllm:request_success_total[1m])` |
| Concurrent requests | `vllm:num_requests_running` |
| Queue depth | `vllm:num_requests_waiting` |
| Time to first token | `vllm:time_to_first_token_seconds` |
| Model latency | `vllm:e2e_request_latency_seconds` |
| Errors | `http_requests_total{status=~"[45]xx"}` |

If you set up only one alert, make it `vllm:num_requests_waiting`. In my test it sat at zero until the limit, then climbed to 64.

## When one GPU isn't enough

Karpenter adds nodes when pods are waiting for one, and removes empty nodes after five minutes. What it *won't* do is add more copies of your model. That's your autoscaler's job, so point it at queue depth.

What if the model doesn't fit on one node? LWS runs a group of pods as a single unit. Add Elastic Fabric Adapter (EFA) for traffic between nodes, and put the weights in Amazon S3 ahead of time.

But check the size first. Amazon Ergo has 1.1T parameters, and its chart preset still uses one machine: an 8-GPU `p6-b300.48xlarge`. (If you'd rather not own that bill, Amazon Bedrock offers Ergo as an API.)

## The gotchas, all in one place

- **One extra character can stop your deployment.** I named my cluster `inference-prod-eks`. That's 18 characters, which pushed an IAM role prefix over its limit and failed `terraform plan`. Use 17 or fewer.
- **Cold start is mostly a download.** Karpenter had a node up in 36 seconds. Pulling the 11.6 GB image took three minutes of the six. If you want faster starts, work on the image, not the node.
- **Don't autoscale on GPU memory.** vLLM grabs it at startup, so `DCGM_FI_DEV_FB_USED` sits near 94% of the GPU with zero traffic.
- **Don't chase the last few percent.** That final 9% of throughput came with a 12-second wait.
- **No metrics doesn't mean no problems.** Add the two `PodMonitor` objects before you need them.

Two of these would make nice small contributions to `awslabs/ai-on-eks`: a length check on `name` in `variables.tf`, and default `PodMonitor` resources for vLLM and `dcgm-exporter`.

## Clean up (please don't skip this)

An idle GPU bills just like a busy one. Delete in this order, so Karpenter removes the GPU nodes first:

```bash
helm uninstall qwen3-1-7b
kubectl delete nodepool gpu-inference-pool
./cleanup.sh # runs terraform destroy
```

The Terraform state bucket stays behind. If you're done for good, delete it by hand.

## Your turn

Find the KV cache size in your own vLLM startup log and divide it by `max_num_seqs`. Is your typical request above or below that number?

If you don't know, that's your next ten minutes sorted. The code, manifests, and diagrams are in the [companion repository](https://github.com/schinchli/amazon-eks-vllm-inference). And if one model turns into several, look at the blueprint's Envoy AI Gateway option next.
