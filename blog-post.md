# We load-tested an inference-ready Amazon EKS cluster. GPU memory was not the limit.

*How a 320-request benchmark on `g5.2xlarge` hit `max_num_seqs = 256` at 43% KV cache, plus the `awslabs/ai-on-eks` gotchas to fix before production.*

**Advanced (300)** | Amazon EKS, Generative AI, Technical How-to

This post deploys Qwen 3 1.7B with vLLM on Amazon Elastic Kubernetes Service (Amazon EKS). Self-hosting keeps prompts in your account, ties cost to compute, and lets models share one platform.

Most EKS inference guides stop when the pod turns Ready. Here is what actually happened when we sent 320 concurrent requests at a single 24 GB GPU.

The blueprint changes often, so pin `awslabs/ai-on-eks` to commit `ba8d15004386fbfa61ae01c6e0c5f01bd28069d0`.

## What is the inference-ready-cluster blueprint

The [blueprint](https://github.com/awslabs/ai-on-eks/tree/main/infra/solutions/inference-ready-cluster) is a Terraform configuration for GPU and AWS Neuron inference. Its companion, [ai-on-eks-charts](https://github.com/awslabs/ai-on-eks-charts), provides Helm presets.

- **Benefits:** Karpenter, KubeRay, LeaderWorkerSet (LWS), Prometheus, and Grafana arrive already integrated.
- **Use cases:** private chat endpoints, batch inference, and models too large for one node.

## Solution overview

![Architecture of vLLM inference on Amazon EKS across four Availability Zones](images/amazon-eks-vllm-inference-architecture-1.png)
*Figure 1: Where every component runs.*

1. The client sends an OpenAI-compatible request through a port-forward. In production, use a load balancer.
2. The request reaches the vLLM pod.
3. vLLM generates tokens on a GPU node that Karpenter launched.
4. The response returns, and Prometheus collects metrics.

The VPC spans four Availability Zones, which gives Karpenter more places to find capacity. GPU pods stay in one zone. Traffic between zones adds latency and is billed in both directions, which matters most when a model spans nodes.

Critical add-ons run on a managed node group. Karpenter should not run on nodes that it can remove.

![Terraform, Argo CD, and model layers of the Amazon EKS build](images/amazon-eks-terraform-argocd-build-layers-2.png)
*Figure 2: Terraform, then Argo CD, then your model.*

## Prerequisites

- Terraform 1.11 or later, AWS CLI, `kubectl`, and Helm 3.12 or later
- An EC2 quota of at least 8 vCPUs for **Running On-Demand G and VT instances**

## Step 1: Provision the cluster with Terraform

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

> **Name limit:** Keep `name` to 17 characters or fewer. Our first name, `inference-prod-eks`, had 18. It exceeded an IAM role prefix limit and failed at `terraform plan`.

```bash
./install.sh
aws eks update-kubeconfig --region us-east-1 --name inference-prod
```

The script runs `terraform apply` in stages, without asking for approval. These settings plan 154 resources. Our [companion repository](https://github.com/schinchli/amazon-eks-vllm-inference) also enables the S3 models bucket and the EFA plugin, for 166.

![Amazon EKS console with healthy cluster workloads](images/amazon-eks-cluster-workloads-3.png)
*Figure 3: Workloads after deployment.*

## Step 2: Configure the GPU NodePool and size GPU memory

The taint keeps ordinary pods off GPU nodes, so an idle node can be removed. EKS adds the matching toleration to pods that request `nvidia.com/gpu`. Save this as `gpu-nodepool.yaml`:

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

vLLM reserves 90 percent of GPU memory by default. After Step 3, `kubectl logs deploy/qwen3-1-7b-vllm` shows how it was spent. Values from a `g5.2xlarge` (NVIDIA A10G, 24 GB):

| What it measures | Value |
|---|---|
| Usable GPU memory | 22.06 GiB |
| vLLM budget (22.06 x 0.9) | 19.85 GiB |
| Model weights | 3.22 GiB |
| Peak activation | 0.6 GiB |
| KV cache | 16.03 GiB |
| KV cache token budget | 150,032 tokens |

Divide the token budget by the tokens per request, prompt plus output:

| Tokens per request | Concurrent requests |
|---|---|
| 8,192 | 18 |
| 2,048 | 73 |
| 512 | 293 |

On paper, 512-token requests should fit 293 at a time. In practice, a 320-request test stopped at 256. The scaling section shows why.

## Step 3: Deploy and test the endpoint

```bash
helm repo add ai-on-eks https://awslabs.github.io/ai-on-eks-charts/
helm install qwen3-1-7b ai-on-eks/inference-charts --version 0.2.13 \
  -f https://raw.githubusercontent.com/awslabs/ai-on-eks-charts/190ee48165284620c57714246d162375059b8fed/charts/inference-charts/values-qwen3-1.7b-vllm.yaml
```

The preset uses the AWS Deep Learning Container for vLLM. Qwen 3 needs no token. For gated models, first create a secret named `hf-token` with the key `token`.

The pod was ready in six minutes: 36 seconds for the node, three minutes for the 11.6 GB image.

![Amazon EKS console with Karpenter GPU node and system nodes](images/amazon-eks-karpenter-gpu-node-4.png)
*Figure 4: Karpenter manages the GPU node.*

![Amazon EC2 console with the running g5.2xlarge GPU instance](images/amazon-ec2-g5-gpu-instance-karpenter-5.png)
*Figure 5: The same node in EC2.*

```bash
kubectl port-forward svc/qwen3-1-7b-vllm 8000:8000
```

In a second terminal:

```bash
curl http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model": "Qwen/Qwen3-1.7B", "max_tokens": 512,
       "messages": [{"role": "user", "content": "What is a KV cache?"}]}'
```

## Scaling for your traffic

We generated load with [`loadtest.py`](https://github.com/schinchli/amazon-eks-vllm-inference/blob/main/loadtest.py), a small Python streaming client that ran inside the vLLM pod. Each request asked for 256 output tokens from one `g5.2xlarge`:

| Concurrent requests | Median time to first token | Output tokens per second |
|---|---|---|
| 1 | 20 ms | 85 |
| 32 | 48 ms | 2,002 |
| 128 | 106 ms | 4,799 |
| 320 (64 queued) | 396 ms | 5,237 |

At 320 requests, vLLM ran 256 and queued 64. The slowest first token took 12 seconds.

![Prometheus graph of vLLM running and queued requests](images/vllm-prometheus-request-queue-6.png)
*Figure 6: Running requests (green) level off at 256, then the queue (blue) grows.*

The KV cache was only 43 percent full. The wall was `max_num_seqs`, the vLLM cap on running requests, which was 256. It was not VRAM.

**What that costs:** 5,237 tokens per second is about 18.85 million output tokens per hour. A `g5.2xlarge` costs about $1.212 per hour On-Demand in `us-east-1`. That is roughly $0.06 per million output tokens at sustained peak load. This is approximate On-Demand compute only. It excludes the NAT gateway, EKS control plane, system nodes, and EBS. Idle time raises the real figure.

Karpenter adds nodes for pending pods and removes empty ones after five minutes. It does not add replicas, so autoscale on queue depth.

For models that exceed one node, LWS runs a group of pods as one unit. Add Elastic Fabric Adapter (EFA) for traffic between nodes, and pre-stage weights in Amazon S3. Check the size first: Amazon Ergo has 1.1T parameters, yet its chart preset uses one 8-GPU `p6-b300.48xlarge`. Amazon Bedrock offers Ergo as an API.

## Monitoring the cluster

This limit is easy to miss. At this commit, Prometheus does not scrape vLLM or `dcgm-exporter` by default. The GPU memory reading does not help either: it sits near 94 percent even when idle.

Add two `PodMonitor` objects. This one covers vLLM. For GPUs, select `app.kubernetes.io/name: dcgm-exporter` in the `monitoring` namespace.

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

Confirm that both exist:

```bash
kubectl get podmonitor -n monitoring
```

Amazon CloudWatch shows CPU for the instances, but not GPU or memory without an agent.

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

## What we learned differently

- **Concurrency hit a scheduler limit before memory ran out.** Size replicas on `max_num_seqs` and queue depth (`vllm:num_requests_waiting`), not on VRAM alone.
- **GPU memory is a misleading autoscaling signal.** vLLM pre-allocates 90 percent of usable VRAM at startup. `DCGM_FI_DEV_FB_USED` stays near 94 percent of the GPU at zero traffic.
- **Name length and scraping defaults catch you early.** Cluster names over 17 characters fail at `terraform plan`. vLLM and `dcgm-exporter` each need an explicit `PodMonitor`.
- **Cold start is mostly image pull, not node boot.** Karpenter launched the `g5.2xlarge` in 36 seconds. Pulling the 11.6 GB image took three minutes of the six-minute startup.

Two of these are small fixes worth contributing upstream to `awslabs/ai-on-eks`: a length check on `name` in `variables.tf`, and default `PodMonitor` resources for vLLM and `dcgm-exporter`.

## Clean up

Delete in this order, so Karpenter removes GPU nodes first:

```bash
helm uninstall qwen3-1-7b
kubectl delete nodepool gpu-inference-pool
./cleanup.sh # runs terraform destroy
```

The Terraform state bucket remains. Delete it manually if you do not plan to redeploy.

## Conclusion

You now have a tainted GPU pool, measured capacity, and metrics that show the real limit. Next, consider the repository's Envoy AI Gateway blueprint for routing across models.
