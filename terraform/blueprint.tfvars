# Settings for awslabs/ai-on-eks, solution "inference-ready-cluster".
# Checked against commit ba8d15004386fbfa61ae01c6e0c5f01bd28069d0.
# scripts/deploy.sh copies this file over terraform/blueprint.tfvars in the solution folder,
# which is the file the upstream installer reads.

name                = "inference-prod" # 17 characters at most: it is part of an IAM role name prefix
region              = "us-east-1"
eks_cluster_version = "1.35" # the version the upstream blueprint sets

# The base module defaults to 6 zones, capped at what the region has.
availability_zones_count = 4
single_nat_gateway       = true # false gives one NAT gateway per zone

# Distributed inference
enable_kuberay_operator          = true
enable_leader_worker_set         = true
enable_aws_efa_k8s_device_plugin = true

# Prometheus, Grafana, Fluent Bit, OpenSearch and the AI/ML dashboards
enable_ai_ml_observability_stack = true

# S3 bucket and Pod Identity roles for model weights
enable_s3_models_storage = true

# On in the upstream blueprint, not needed for this walkthrough
enable_aibrix_stack = false

# Two things have no variable upstream:
# - Single-AZ GPU placement: pinned in manifests/gpu-nodepool.yaml.
# - Custom tags: scripts/deploy.sh sets them with TF_AWS_DEFAULT_TAGS_*.

enable_cluster_addons = {
  coredns                         = true
  kube-proxy                      = true
  vpc-cni                         = true
  eks-pod-identity-agent          = true
  metrics-server                  = true
  eks-node-monitoring-agent       = true
  amazon-cloudwatch-observability = false
}
