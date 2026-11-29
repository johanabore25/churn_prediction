# Pin Terraform and provider versions for predictable infrastructure behavior.
terraform {
  required_version = ">= 1.5.0"

  # Store Terraform state centrally so GitHub Actions runs share one state file.
  backend "s3" {
    bucket         = "churn-prediction-tfstate-857109627326"
    key            = "churn-prediction/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "churn-prediction-tfstate-lock"
    encrypt        = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

# Configure AWS resources in the selected region.
provider "aws" {
  region = var.aws_region
}

# Input variables keep environment-specific values out of the resource definitions.
variable "aws_region" {
  description = "AWS region for the Week 1 infrastructure."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Short, lowercase name used in resource names."
  type        = string
  default     = "churn-prediction"
}

variable "budget_email" {
  description = "Email address that receives AWS Budget alerts."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.budget_email))
    error_message = "budget_email must be a valid email address."
  }
}

variable "monthly_budget_usd" {
  description = "Monthly AWS cost budget in USD."
  type        = number
  default     = 5

  validation {
    condition     = var.monthly_budget_usd > 0
    error_message = "monthly_budget_usd must be greater than zero."
  }
}

# Add a random suffix because S3 bucket names must be globally unique.
resource "random_id" "bucket_suffix" {
  byte_length = 4
}

locals {
  name_prefix    = lower(replace(var.project_name, "_", "-"))
  bucket_suffix  = random_id.bucket_suffix.hex
  raw_bucket     = "${local.name_prefix}-raw-${local.bucket_suffix}"
  curated_bucket = "${local.name_prefix}-curated-${local.bucket_suffix}"
}

# Notify the owner before the monthly AWS spend reaches the budget limit.
resource "aws_budgets_budget" "monthly" {
  name         = "${local.name_prefix}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # Alert when actual spending reaches 80% of the budget.
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_email]
  }

  # Alert when AWS forecasts spending will reach 80% of the budget.
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget_email]
  }

  # Alert when actual spending exceeds the full budget.
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_email]
  }

  # Alert when AWS forecasts spending will exceed the full budget.
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget_email]
  }
}

# Customer-managed encryption key used by both S3 data buckets.
resource "aws_kms_key" "data" {
  description             = "Customer-managed key for ${local.name_prefix} S3 data"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

# Friendly alias used to identify the data-encryption key.
resource "aws_kms_alias" "data" {
  name          = "alias/${local.name_prefix}-data"
  target_key_id = aws_kms_key.data.key_id
}

# Store unprocessed JSON/event data in the raw bucket.
resource "aws_s3_bucket" "raw" {
  bucket        = local.raw_bucket
  force_destroy = false
}

# Store transformed Parquet datasets in the curated bucket.
resource "aws_s3_bucket" "curated" {
  bucket        = local.curated_bucket
  force_destroy = false
}

# Prevent accidental public access to raw data.
resource "aws_s3_bucket_public_access_block" "raw" {
  bucket                  = aws_s3_bucket.raw.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Prevent accidental public access to curated data.
resource "aws_s3_bucket_public_access_block" "curated" {
  bucket                  = aws_s3_bucket.curated.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Encrypt raw objects with the customer-managed KMS key and reduce KMS API calls.
resource "aws_s3_bucket_server_side_encryption_configuration" "raw" {
  bucket = aws_s3_bucket.raw.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.data.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

# Encrypt curated objects with the customer-managed KMS key and reduce KMS API calls.
resource "aws_s3_bucket_server_side_encryption_configuration" "curated" {
  bucket = aws_s3_bucket.curated.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.data.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

# Preserve previous versions of curated datasets for recovery and auditability.
resource "aws_s3_bucket_versioning" "curated" {
  bucket = aws_s3_bucket.curated.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Limit raw-data storage costs and remove incomplete multipart uploads.
resource "aws_s3_bucket_lifecycle_configuration" "raw" {
  bucket = aws_s3_bucket.raw.id

  # Delete raw objects after 30 days.
  rule {
    id     = "expire-raw-objects"
    status = "Enabled"

    filter {}

    expiration {
      days = 30
    }
  }

  # Remove unfinished uploads after seven days so orphaned parts do not incur cost.
  rule {
    id     = "abort-incomplete-multipart-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# Allow AWS Glue and AWS Lambda services to assume the pipeline role.
data "aws_iam_policy_document" "pipeline_assume_role" {
  statement {
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["glue.amazonaws.com", "lambda.amazonaws.com"]
    }
    actions = ["sts:AssumeRole"]
  }
}

# Shared execution role for the data pipeline services.
resource "aws_iam_role" "pipeline" {
  name               = "${local.name_prefix}-pipeline"
  assume_role_policy = data.aws_iam_policy_document.pipeline_assume_role.json
}

# Grant only the S3 and KMS actions required by the pipeline.
data "aws_iam_policy_document" "pipeline_permissions" {
  # List objects at the bucket level.
  statement {
    effect  = "Allow"
    actions = ["s3:ListBucket"]
    resources = [
      aws_s3_bucket.raw.arn,
      aws_s3_bucket.curated.arn,
    ]
  }

  # Read, write, and delete objects inside either bucket.
  statement {
    effect  = "Allow"
    actions = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [
      "${aws_s3_bucket.raw.arn}/*",
      "${aws_s3_bucket.curated.arn}/*",
    ]
  }

  # Permit KMS operations needed to read and write SSE-KMS objects.
  statement {
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    # Use a wildcard here so bootstrap imports can run before the KMS key is in state.
    resources = ["*"]
  }
}

# Attach the scoped permissions to the pipeline role.
resource "aws_iam_role_policy" "pipeline" {
  name   = "${local.name_prefix}-pipeline-s3-kms"
  role   = aws_iam_role.pipeline.id
  policy = data.aws_iam_policy_document.pipeline_permissions.json
}

# Expose resource identifiers for downstream Terraform modules and deployments.
output "raw_bucket_name" {
  value = aws_s3_bucket.raw.bucket
}

output "curated_bucket_name" {
  value = aws_s3_bucket.curated.bucket
}

output "kms_key_arn" {
  value = aws_kms_key.data.arn
}

output "pipeline_role_arn" {
  value = aws_iam_role.pipeline.arn
}
