# Real-time LLM inference with vLLM on Amazon EKS

Companion code for the write-up: [My GPU had memory to spare. vLLM still made 64 requests wait.](blog-post.md)

It builds an Amazon EKS cluster from the `inference-ready-cluster` blueprint in [awslabs/ai-on-eks](https://github.com/awslabs/ai-on-eks), adds a tainted Karpenter GPU pool, serves Qwen 3 1.7B with vLLM, and measures what one 24 GB GPU can do.

![Architecture of vLLM inference on Amazon EKS across four Availability Zones](images/amazon-eks-vllm-inference-architecture-1.png)

## Results

One `g5.2xlarge` (NVIDIA A10G), 256 output tokens per request, measured inside the cluster on 30 December 2026:

| Concurrent requests | Median time to first token | Output tokens per second |
|---|---|---|
| 1 | 20 ms | 85 |
| 32 | 48 ms | 2,002 |
| 128 | 106 ms | 4,799 |
| 320 (64 queued) | 396 ms | 5,237 |

vLLM stopped at 256 running requests (`max_num_seqs`) with the KV cache less than half full (43 percent in Prometheus, 47 percent when polled directly). GPU memory was not the limit. The write-up shows how to predict which limit you will hit first.

## Cost warning

This creates paid AWS resources. In `us-east-1` the cluster cost roughly $17 per day, plus about $1.21 per hour while the GPU node runs. Run the cleanup script when you finish.

## Prerequisites

- An AWS account and credentials that can create VPC, EKS, IAM, KMS, SQS, and S3 resources
- An EC2 quota of at least 8 vCPUs for **Running On-Demand G and VT instances** in your Region. New accounts often have 0.
- Terraform 1.11 or later, AWS CLI v2, `kubectl`, Helm 3.12 or later, `git`, and `jq`

## Deploy

```bash
git clone https://github.com/schinchli/amazon-eks-vllm-inference.git
cd amazon-eks-vllm-inference
./scripts/deploy.sh
```

The script checks your tools and GPU quota, shows the Terraform plan, and asks you to type the cluster name before it creates the cluster. Before that prompt it creates only the S3 bucket for Terraform state. Our run took 33 minutes.

To change the name or Region, edit `terraform/blueprint.tfvars`. Keep the name to 17 characters or fewer. If you change the Region, also change the zone in `manifests/gpu-nodepool.yaml`.

## Test

```bash
export KUBECONFIG="$PWD/.work/kubeconfig"
kubectl port-forward svc/qwen3-1-7b-vllm 8000:8000
```

In a second terminal:

```bash
curl http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model": "Qwen/Qwen3-1.7B", "max_tokens": 512,
       "messages": [{"role": "user", "content": "What is a KV cache?"}]}'
```

To repeat the load test, run it inside the pod so your own network does not affect the timings:

```bash
export KUBECONFIG="$PWD/.work/kubeconfig"
kubectl exec -i deploy/qwen3-1-7b-vllm -- \
  python3 - http://localhost:8000 1 32 128 320 < loadtest.py
```

## Clean up

```bash
./scripts/cleanup.sh
```

This permanently deletes the model, the GPU nodes, the cluster, the models bucket, and the monitoring data. It keeps the Terraform state bucket, `ai-on-eks-tfstate-<account>-<region>`. Delete that bucket yourself if you do not plan to redeploy. Afterwards, check the EC2 and VPC consoles for anything left behind.

## What is in this repository

| Path | Purpose |
|---|---|
| `blog-post.md` | The full write-up |
| `metadata.md` | Titles, tags, and description for publishing |
| `terraform/blueprint.tfvars` | Settings for the blueprint |
| `manifests/gpu-nodepool.yaml` | Tainted Karpenter GPU pool |
| `manifests/podmonitor-vllm.yaml` | Sends vLLM metrics to Prometheus |
| `manifests/podmonitor-dcgm.yaml` | Sends GPU metrics to Prometheus |
| `manifests/ergo-multinode-notes.md` | Notes on larger models (not deployed) |
| `scripts/` | Deploy, cleanup, and shared settings |
| `loadtest.py` | Streaming load test, standard library only |
| `diagrams/` | Editable Excalidraw sources |
| `images/` | Diagrams and masked console screenshots |

## Pinned versions

| Source | Version |
|---|---|
| `awslabs/ai-on-eks` | `ba8d15004386fbfa61ae01c6e0c5f01bd28069d0` |
| `awslabs/ai-on-eks-charts` values | `190ee48165284620c57714246d162375059b8fed` |
| `inference-charts` Helm chart | `0.2.13` |
| Amazon EKS | 1.35 |

The blueprint's monitoring add-on follows the latest commit of another repository, so that part is not pinned.

## Tested and not tested

- **Tested:** the full deployment in `us-east-1`, the endpoint, the load test, and both `PodMonitor` resources.
- **Not tested:** other Regions, scaling past one GPU node, multi-node models, and a full run of `cleanup.sh`.

## Security notes

- The endpoint has no authentication and is reachable only through `kubectl port-forward`. Add authentication before you expose it.
- The blueprint gives the EKS API a public endpoint. Restrict it for production use.
- Grafana starts with the blueprint's default password. Change it before you share access.
