# Shared settings for deploy.sh and cleanup.sh. Sourced, not run.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$ROOT/.work"
REPO="$WORK/ai-on-eks"
SOLUTION="$REPO/infra/solutions/inference-ready-cluster"

# Pinned upstream versions
REPO_COMMIT="ba8d15004386fbfa61ae01c6e0c5f01bd28069d0"
CHARTS_COMMIT="190ee48165284620c57714246d162375059b8fed"
CHART_VERSION="0.2.13"

RELEASE="qwen3-1-7b"
SERVICE="qwen3-1-7b-vllm"
NODEPOOL="gpu-inference-pool"

tfvar() { sed -nE "s/^$1[[:space:]]*=[[:space:]]*\"([^\"]+)\".*/\1/p" "$ROOT/terraform/blueprint.tfvars"; }
CLUSTER="$(tfvar name)"
REGION="$(tfvar region)"

# A separate kubeconfig, so these scripts never touch your current kubectl context
export KUBECONFIG="$WORK/kubeconfig"

# Keep the AWS CLI from opening a pager in the middle of a run
export AWS_PAGER=""

# The blueprint has no "tags" variable. The AWS provider reads these for every resource
# Terraform creates. Nodes launched by Karpenter do not get them.
export TF_AWS_DEFAULT_TAGS_Environment="production"
export TF_AWS_DEFAULT_TAGS_Workload="ai-inference"
export TF_AWS_DEFAULT_TAGS_ManagedBy="terraform"

die() { echo "ERROR: $*" >&2; exit 1; }

check_tools() {
  [ -n "$CLUSTER" ] && [ -n "$REGION" ] || die "name and region must be set in terraform/blueprint.tfvars"
  local t
  for t in git terraform aws kubectl helm jq; do
    command -v "$t" >/dev/null || die "$t is not installed"
  done
  aws sts get-caller-identity >/dev/null || die "no working AWS credentials"
}

# Check out the pinned commit and put our settings where the upstream scripts read them
fetch_blueprint() {
  mkdir -p "$REPO"
  [ -d "$REPO/.git" ] || git -C "$REPO" init -q
  git -C "$REPO" fetch -q --depth 1 https://github.com/awslabs/ai-on-eks.git "$REPO_COMMIT"
  git -C "$REPO" checkout -q -f "$REPO_COMMIT"
  cp "$ROOT/terraform/blueprint.tfvars" "$SOLUTION/terraform/blueprint.tfvars"
}

confirm() {
  local answer
  read -r -p "$1 Type the cluster name ($CLUSTER) to continue: " answer
  [ "$answer" = "$CLUSTER" ] || die "stopped, nothing was changed by this step"
}
