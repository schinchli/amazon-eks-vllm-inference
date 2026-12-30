#!/usr/bin/env bash
# Deletes the model, the GPU nodes and then everything Terraform created.
# That includes the model weights bucket and the monitoring data. It cannot be undone.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

check_tools
confirm "This permanently deletes the cluster in $REGION and its data."
fetch_blueprint

# Skipped when the cluster is already gone, so the script can be run again after a failure
if aws eks update-kubeconfig --region "$REGION" --name "$CLUSTER" --kubeconfig "$KUBECONFIG"; then
  echo "==> 1/3 Helm release"
  helm uninstall "$RELEASE" --ignore-not-found --wait

  echo "==> 2/3 GPU NodePool (waits until Karpenter has terminated its nodes)"
  kubectl delete nodepool "$NODEPOOL" --ignore-not-found --timeout=15m
fi

echo "==> 3/3 Terraform destroy"
# The upstream script also removes the remaining NodePools and leftover EBS volumes
(cd "$SOLUTION" && ./cleanup.sh)

ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
echo "Done. The Terraform state bucket was kept: ai-on-eks-tfstate-$ACCOUNT-$REGION"
