#!/usr/bin/env bash
# Builds the cluster and serves Qwen 3 1.7B with vLLM.
# THIS COSTS MONEY from the apply step until scripts/cleanup.sh has finished.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

echo "==> 1/6 Checks"
check_tools
ZONE="$(grep -oE '"[a-z]+-[a-z]+-[0-9][a-z]"' "$ROOT/manifests/gpu-nodepool.yaml" | tr -d '"')"
[[ "$ZONE" == "$REGION"[a-z] ]] || die "zone '$ZONE' in gpu-nodepool.yaml is not in region $REGION"

# L-DB2E81BA: Running On-Demand G and VT instances, counted in vCPUs. The smallest node here has 8.
QUOTA="$(aws service-quotas get-service-quota --region "$REGION" --service-code ec2 \
  --quota-code L-DB2E81BA --query Quota.Value --output text)"
[ "${QUOTA%.*}" -ge 8 ] || die "on-demand G quota in $REGION is $QUOTA vCPUs, at least 8 needed"

echo "==> 2/6 Terraform init and plan"
fetch_blueprint
mkdir -p "$SOLUTION/terraform/_LOCAL"
cp -R "$REPO"/infra/base/terraform/* "$SOLUTION/terraform/_LOCAL"
# The upstream helpers are not written for "set -eu". The subshell returns the plan's exit code.
# bootstrap creates the S3 bucket that holds the Terraform state.
(
  set +eu
  cd "$SOLUTION/terraform/_LOCAL" || exit 1
  source ./common.sh
  bootstrap
  terraform_cleanup
  terraform_init && terraform_plan
)

echo "==> 3/6 Terraform apply"
confirm "This creates paid AWS resources in $REGION."
# The upstream installer applies VPC, EKS, Karpenter and Argo CD in order, then the rest.
(cd "$SOLUTION" && ./install.sh)

echo "==> 4/6 kubeconfig and health checks"
aws eks update-kubeconfig --region "$REGION" --name "$CLUSTER" --kubeconfig "$KUBECONFIG"
kubectl wait --for=condition=Ready nodes -l NodeGroupType=core --timeout=10m
kubectl -n kube-system rollout status deployment/karpenter --timeout=5m
# Argo CD installs monitoring after Terraform returns, so wait for Grafana to appear first
for _ in $(seq 60); do
  kubectl -n monitoring get deployment kube-prometheus-stack-grafana >/dev/null 2>&1 && break
  sleep 10
done
kubectl -n monitoring rollout status deployment/kube-prometheus-stack-grafana --timeout=10m

echo "==> 5/6 GPU NodePool"
kubectl get ec2nodeclass gpu
kubectl apply -f "$ROOT/manifests/gpu-nodepool.yaml"
kubectl wait --for=condition=Ready "nodepool/$NODEPOOL" --timeout=2m

echo "==> 6/6 Qwen 3 1.7B on vLLM"
helm repo add ai-on-eks https://awslabs.github.io/ai-on-eks-charts/ --force-update
helm repo update ai-on-eks
helm upgrade --install "$RELEASE" ai-on-eks/inference-charts --version "$CHART_VERSION" \
  -f "https://raw.githubusercontent.com/awslabs/ai-on-eks-charts/$CHARTS_COMMIT/charts/inference-charts/values-qwen3-1.7b-vllm.yaml"
kubectl rollout status "deployment/$SERVICE" --timeout=30m
# Without these, Prometheus collects no vLLM or GPU metrics
kubectl apply -f "$ROOT/manifests/podmonitor-vllm.yaml" -f "$ROOT/manifests/podmonitor-dcgm.yaml"

cat <<MSG

Ready. To test it:
  export KUBECONFIG="$KUBECONFIG"
  kubectl port-forward svc/$SERVICE 8000:8000

When you are done, stop the charges with: $ROOT/scripts/cleanup.sh
MSG
