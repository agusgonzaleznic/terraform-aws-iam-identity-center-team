# Applies the whole module to LocalStack instead of AWS. This is the example the
# Terratest suite in test/ runs. It needs a LocalStack image with the paid
# services (Cognito, AppSync and Amplify are not in the free one).
#
#   LOCALSTACK_AUTH_TOKEN=... localstack start -d
#   terraform init && terraform apply

terraform {
  required_version = ">= 1.8"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.75"
    }
  }
}

variable "localstack_endpoint" {
  description = "Where LocalStack listens."
  type        = string
  default     = "http://localhost:4566"
}

variable "name" {
  description = "Prefix for every resource name. The tests pass a unique one."
  type        = string
  default     = "team"
}

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true

  endpoints {
    amplify         = var.localstack_endpoint
    appsync         = var.localstack_endpoint
    cloudtrail      = var.localstack_endpoint
    cloudwatchlogs  = var.localstack_endpoint
    cognitoidentity = var.localstack_endpoint
    cognitoidp      = var.localstack_endpoint
    dynamodb        = var.localstack_endpoint
    iam             = var.localstack_endpoint
    kms             = var.localstack_endpoint
    lambda          = var.localstack_endpoint
    sfn             = var.localstack_endpoint
    sns             = var.localstack_endpoint
    sqs             = var.localstack_endpoint
    sts             = var.localstack_endpoint
  }
}

module "team" {
  source = "../.."

  name               = var.name
  idc_login_url      = "https://d-1234567890.awsapps.com/start"
  team_admin_group   = "team-admins"
  team_auditor_group = "team-auditors"

  # Nothing here is worth protecting, and the tests must be able to destroy it.
  deletion_protection = false

  # LocalStack does not emulate CloudTrail Lake (checked with 2026.12.0), so the
  # module is told a store already exists and creates none.
  cloudtrail_event_data_store_arn = "arn:aws:cloudtrail:us-east-1:000000000000:eventdatastore/00000000-0000-0000-0000-000000000000"
}

output "name" {
  value = var.name
}

output "app_url" {
  value = module.team.app_url
}

output "saml_application" {
  value = module.team.saml_application
}

output "user_pool_id" {
  value = module.team.user_pool_id
}

output "graphql_api" {
  value = module.team.graphql_api
}

output "table_names" {
  value = module.team.table_names
}

output "notification_topic_arn" {
  value = module.team.notification_topic_arn
}

output "event_data_store_arn" {
  value = module.team.event_data_store_arn
}
