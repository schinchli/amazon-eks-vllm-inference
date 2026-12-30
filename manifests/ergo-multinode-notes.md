# Scaling the same cluster to large MoE models

Reference notes. Nothing here has been deployed. Sources: `ai-on-eks` at `ba8d150`, `ai-on-eks-charts` at `190ee48`, the Ergo model card and the vLLM recipe for Ergo.

## Start with the size of the weights

Amazon Ergo has 1.1T total parameters and 55B active. The default MXFP4 checkpoint is a 626 GB download (about 583 GiB).

| Instance | GPUs | GPU memory | Ergo |
|---|---|---|---|
| `p4d.24xlarge` | 8 x A100 | 320 GiB | Too small for one node, no published recipe |
| `p5.48xlarge` | 8 x H100 | 640 GiB | Little room left for KV cache, no published recipe |
| `p5en.48xlarge` | 8 x H200 | 1,128 GiB | One node, vLLM preset available |
| `p6-b300.48xlarge` | 8 x B300 | 2,149 GiB | One node, used by the chart's `values-amazon-ergo-vllm.yaml` |
| `trn1`, `inf2` | Neuron | varies | No Ergo recipe found. Use them for models the Neuron presets cover |

So Ergo does not need LeaderWorkerSet (LWS) on H200 or B300 nodes. Use LWS when a model does not fit on one node.

## 1. Accelerator nodes

The blueprint already creates Karpenter NodePools for `p5`, `p5e`, `p5en`, `p6-b200` and `p6-b300`, with EFA network interfaces, and a `neuron` NodePool. `p4d` is not in that list. Do not add these types to `gpu-inference-pool`: its EC2NodeClass has no EFA interfaces and its limits are too low.

Request the P quota first (`L-417A185B`, On-Demand P instances). One `p5en` or `p6-b300` node needs 192 vCPUs.

## 2. LeaderWorkerSet and EFA

`terraform/blueprint.tfvars` already sets `enable_leader_worker_set` and `enable_aws_efa_k8s_device_plugin`. The chart ships two LWS presets:

- `values-qwen-3-coder-480b-a35b-instruct-lws-vllm.yaml`: 4 nodes with 8 GPUs each
- `values-llama-4-scout-17b-lws-vllm.yaml`: 2 nodes with 8 GPUs each

They default to G instances and do not request EFA. An override for `p5.48xlarge`:

```yaml
inference:
  modelServer:
    deployment:
      instanceType: p5.48xlarge
      resources:
        gpu:
          requests:
            nvidia.com/gpu: 8
            vpc.amazonaws.com/efa: 32
          limits:
            nvidia.com/gpu: 8
            vpc.amazonaws.com/efa: 32
```

The container image must also contain the EFA libraries. Check that before relying on it.

## 3. Single-AZ placement

The chart's LWS template sets `leaderworkerset.sigs.k8s.io/exclusive-topology: topology.kubernetes.io/zone`, which keeps a leader and its workers in one zone. It also means one zone hosts only one such group.

## 4. Weights in S3

Option A, supported by the chart: copy the model into the bucket Terraform created, then stream it.

```yaml
# Release 1: copy job
s3ModelCopy:
  model: Amazon-FMR/Ergo
  s3Bucket: YOUR_MODELS_BUCKET # terraform output s3_models_buckets_name
  namespace: default
  serviceAccountName: s3-models-sync-sa
```

```yaml
# Release 2: extra values for the model server
modelPath: s3://YOUR_MODELS_BUCKET/Amazon-FMR/Ergo
serviceAccountName: inference-sa
vllm:
  loadFormat: runai_streamer
```

Check that the vLLM image includes the Run:ai streamer with S3 support.

Option B: Mountpoint for Amazon S3 CSI Driver, an EKS add-on that the blueprint does not install.

```bash
aws eks create-addon --cluster-name inference-prod --region us-east-1 \
  --addon-name aws-mountpoint-s3-csi-driver \
  --pod-identity-associations serviceAccount=s3-csi-driver-sa,roleArn=YOUR_S3_READ_ROLE_ARN
```

Then create a static PersistentVolume for the bucket. The vLLM chart template has no setting for extra volumes, so this needs a chart change or your own Deployment.

## 5. The low-ops alternative

If running 8-GPU nodes is not the goal, Ergo is also available as a managed model on Amazon Bedrock (`amazon.ergo-1.0`), with no GPU quota or weights to manage.
