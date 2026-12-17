# Run in the organization's management account. Registers the TEAM account as
# delegated administrator for the three services TEAM reads from or writes to,
# as upstream's deployment/init.sh does.
#
# Trusted access for the same services must already be enabled in the
# organization (aws_organizations_organization.aws_service_access_principals,
# or "aws organizations enable-aws-service-access"). It is not managed here
# because that list belongs to whatever manages the organization itself.

terraform {
  required_version = ">= 1.17"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
  }
}

variable "team_account_id" {
  description = "ID of the account TEAM is deployed in."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.team_account_id))
    error_message = "Must be a 12-digit account ID."
  }
}

variable "service_principals" {
  description = "Services to delegate. Remove one if the account is already its delegated administrator and managed elsewhere."
  type        = set(string)
  default     = ["account.amazonaws.com", "cloudtrail.amazonaws.com", "sso.amazonaws.com"]
}

resource "aws_organizations_delegated_administrator" "this" {
  for_each = var.service_principals

  account_id        = var.team_account_id
  service_principal = each.value
}

output "service_principals" {
  description = "Services the TEAM account is delegated administrator for."
  value       = sort([for d in aws_organizations_delegated_administrator.this : d.service_principal])
}
