terraform {
  required_version = "= 1.17.3"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "= 6.75.0"
    }
  }
}

locals {
  endpoint = "http://127.0.0.1:4566"
}

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
  skip_region_validation      = true
  s3_use_path_style           = true

  endpoints {
    cloudtrail = local.endpoint
    ec2        = local.endpoint
    ecr        = local.endpoint
    eks        = local.endpoint
    iam        = local.endpoint
    s3         = local.endpoint
    sqs        = local.endpoint
    sts        = local.endpoint
  }
}

resource "aws_s3_bucket" "orders" {
  bucket        = "floci-lab-orders"
  force_destroy = true
}

resource "aws_s3_bucket" "audit" {
  bucket        = "floci-lab-audit"
  force_destroy = true
}

resource "aws_sqs_queue" "dead_letter" {
  name = "floci-lab-orders-dlq"
}

resource "aws_sqs_queue" "orders" {
  name                       = "floci-lab-orders"
  visibility_timeout_seconds = 30
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dead_letter.arn
    maxReceiveCount     = 3
  })
}

resource "aws_iam_user" "reader" {
  name = "floci-lab-reader"
}

resource "aws_iam_user_policy" "reader" {
  name = "read-orders"
  user = aws_iam_user.reader.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = "${aws_s3_bucket.orders.arn}/*"
    }]
  })
}

resource "aws_s3_bucket_policy" "audit" {
  bucket = aws_s3_bucket.audit.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = aws_s3_bucket.audit.arn
      },
      {
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.audit.arn}/AWSLogs/000000000000/*"
        Condition = { StringEquals = { "s3:x-amz-acl" = "bucket-owner-full-control" } }
      }
    ]
  })
}

resource "aws_cloudtrail" "lab" {
  name                          = "floci-lab"
  s3_bucket_name                = aws_s3_bucket.audit.id
  include_global_service_events = true
  enable_logging                = true
  depends_on                    = [aws_s3_bucket_policy.audit]

  event_selector {
    include_management_events = true
    read_write_type           = "All"
    data_resource {
      type   = "AWS::S3::Object"
      values = ["${aws_s3_bucket.orders.arn}/"]
    }
  }
}

output "orders_queue_url" {
  value = aws_sqs_queue.orders.url
}
