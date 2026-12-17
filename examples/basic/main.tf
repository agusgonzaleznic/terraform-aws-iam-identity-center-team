terraform {
  required_version = ">= 1.17"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.75"
    }
  }
}

provider "aws" {
  region = "eu-central-1"
}

module "team" {
  source = "../.."

  idc_login_url      = "https://d-1234567890.awsapps.com/start"
  team_admin_group   = "team-admins"
  team_auditor_group = "team-auditors"

  # Set after the IAM Identity Center application exists (see the README).
  saml_metadata_url = null
}

output "app_url" {
  value = module.team.app_url
}

output "saml_application" {
  value = module.team.saml_application
}
