# AWS MLOps & Data Pipelines Capstone

This repository contains the Week 1 Terraform foundation for an eight-week AWS MLOps and data-pipeline project.

Week 1 provisions a monthly AWS cost budget, a rotating customer-managed KMS key, private SSE-KMS encrypted raw and curated S3 buckets, curated-bucket versioning, raw-data lifecycle cleanup, and a least-privilege Glue/Lambda pipeline role.

## Prerequisites

- Terraform >= 1.5
- AWS CLI v2
- An AWS identity permitted to create the Week 1 resources
- Bash, such as Git Bash or WSL on Windows

Verify AWS access before deploying:

```bash
aws sts get-caller-identity
```

Configure a local profile with `aws configure --profile <name>` and export it as `AWS_PROFILE`, or use IAM Identity Center with `aws configure sso` and `aws sso login`.

## Local deployment

Copy the example variables file and set the address for AWS Budget alerts:

```bash
cp infrastructure/terraform.tfvars.example infrastructure/terraform.tfvars
```

Then deploy:

```bash
./scripts/deploy.sh your-email@example.com
```

The script verifies AWS identity, initializes Terraform, checks formatting and validity, creates a temporary plan, applies it, and removes the plan file afterward.

## GitHub Actions deployment with OIDC

The workflow runs formatting and validation on pull requests and pushes to `main`. A push to `main` also plans and applies using short-lived AWS credentials from GitHub OIDC; no long-lived AWS access key is stored in GitHub.

One-time AWS setup:

1. Create an IAM OIDC identity provider for `https://token.actions.githubusercontent.com` with audience `sts.amazonaws.com`.
2. Create a GitHub deployment IAM role with a trust policy restricted to this repository and the `main` branch, for example with the subject condition `repo:OWNER/REPOSITORY:ref:refs/heads/main`.
3. Attach a permissions policy containing only the actions needed for this Terraform stack: AWS Budgets, KMS, S3, IAM role/policy management, and `sts:GetCallerIdentity`.
4. In **Settings → Secrets and variables → Actions → Variables**, add:

   - `AWS_ROLE_ARN`: the GitHub deployment role ARN
   - `AWS_REGION`: for example `us-east-1`
   - `BUDGET_EMAIL`: the address for budget alerts

5. Push to `main`. Review the plan in Actions before any production-environment approval, if protection is enabled.

The GitHub deployment role is separate from the pipeline role created by Terraform. The former deploys infrastructure; the latter is trusted by Glue and Lambda at runtime.

## Verification

After deployment:

```bash
cd infrastructure
terraform output
aws s3api get-bucket-encryption --bucket "$(terraform output -raw raw_bucket_name)"
aws s3api get-bucket-encryption --bucket "$(terraform output -raw curated_bucket_name)"
aws s3api get-bucket-versioning --bucket "$(terraform output -raw curated_bucket_name)"
aws kms describe-key --key-id "$(terraform output -raw kms_key_arn)"
```

Do not commit `terraform.tfvars`, Terraform state, access keys, `.env` files, or other local secrets.
