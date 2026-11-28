#!/usr/bin/env bash
set -euo pipefail

# Deploy Week 1 infrastructure without persisting a plan file or credentials.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
TF_DIR="${REPO_ROOT}/infrastructure"

ALERT_EMAIL="${1:-${TF_VAR_budget_email:-}}"
if [[ -z "${ALERT_EMAIL}" ]]; then
  echo "Usage: $0 <alert_email>" >&2
  echo "Or set TF_VAR_budget_email before running the script." >&2
  exit 1
fi

command -v aws >/dev/null 2>&1 || { echo "AWS CLI is required." >&2; exit 1; }
command -v terraform >/dev/null 2>&1 || { echo "Terraform is required." >&2; exit 1; }

echo "Using AWS identity:"
aws sts get-caller-identity

cd "${TF_DIR}"
terraform init -input=false
terraform fmt -check -recursive
terraform validate
trap 'rm -f "${TF_DIR}/week1.tfplan"' EXIT
terraform plan -input=false -out=week1.tfplan -var="budget_email=${ALERT_EMAIL}"
terraform apply -input=false -auto-approve week1.tfplan

echo "Week 1 infrastructure deployed successfully."
