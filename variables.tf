variable "name" {
  description = "Prefix for every resource name. Change it to run more than one copy in an account and Region."
  type        = string
  default     = "team"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,19}$", var.name))
    error_message = "Use 2 to 20 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "idc_login_url" {
  description = "IAM Identity Center access portal URL, for example https://d-1234567890.awsapps.com/start. Shown in the app and used in notifications."
  type        = string
}

variable "team_admin_group" {
  description = "Display name of the IAM Identity Center group whose members administer TEAM."
  type        = string
}

variable "team_auditor_group" {
  description = "Display name of the IAM Identity Center group whose members audit TEAM."
  type        = string
}

variable "saml_metadata_url" {
  description = "SAML metadata URL of the IAM Identity Center application created for TEAM. Leave null for the first apply, create the application from the saml_application outputs, then set it."
  type        = string
  default     = null
}

variable "custom_domain" {
  description = "Host name the app is served on, for example team.example.com. Used for the sign-in redirect URLs. Null uses the Amplify default domain. The domain association itself is not managed here."
  type        = string
  default     = null
}

variable "cognito_domain_prefix" {
  description = "Prefix of the Cognito hosted UI domain. Must be unique in the Region. Null uses the value of name, a hyphen and ten characters derived from the account ID."
  type        = string
  default     = null
}

variable "enable_machine_auth" {
  description = "Create the Cognito resource server and client_credentials app client that upstream's api-machine-auth.sh creates, for managing TEAM policies from automation. Its secret makes the holder a TEAM administrator, and anyone who may call cognito-idp:DescribeUserPoolClient on the pool, or read the Terraform state, can read the secret."
  type        = bool
  default     = false
}

variable "cloudtrail_audit_logs" {
  description = "Management events the TEAM CloudTrail Lake event data store ingests: read_write, read, write or none. Ignored when cloudtrail_event_data_store_arn is set."
  type        = string
  default     = "read_write"

  validation {
    condition     = contains(["read_write", "read", "write", "none"], var.cloudtrail_audit_logs)
    error_message = "Must be read_write, read, write or none."
  }
}

variable "cloudtrail_event_data_store_arn" {
  description = "ARN of an existing CloudTrail Lake event data store to query for session activity. Null creates one. If the store is encrypted with a customer managed key, that key must let the roles of teamgetLogs and teamqueryLogs use kms:Decrypt and kms:GenerateDataKey: the module grants this only for the store it creates."
  type        = string
  default     = null
}

variable "cloudtrail_organization_enabled" {
  description = "Collect events from every account in the organization. Needs the account to be the management account or a CloudTrail delegated administrator."
  type        = bool
  default     = true
}

variable "cloudtrail_retention_days" {
  description = "Retention of the event data store this module creates. Upstream uses 7."
  type        = number
  default     = 7
}

variable "cloudtrail_termination_protection" {
  description = "Protect the event data store this module creates from deletion. It holds the record of what people did with elevated access. Upstream leaves it off."
  type        = bool
  default     = true
}

variable "ou_cache_ttl" {
  description = "Seconds the list of accounts in an OU is cached."
  type        = number
  default     = 604800
}

variable "point_in_time_recovery" {
  description = "Enable point-in-time recovery on the DynamoDB tables."
  type        = bool
  default     = true
}

variable "deletion_protection" {
  description = "Protect the DynamoDB tables and the Cognito user pool from deletion."
  type        = bool
  default     = true
}

variable "log_retention_in_days" {
  description = "Retention of the Lambda, AppSync and Step Functions log groups."
  type        = number
  default     = 365
}

variable "tags" {
  description = "Tags added to every resource that supports them."
  type        = map(string)
  default     = {}
}
