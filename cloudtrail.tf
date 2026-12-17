# CloudTrail Lake event data store the app queries to show what a user did
# during an elevated session.

locals {
  create_event_data_store = var.cloudtrail_event_data_store_arn == null
  event_data_store_arn    = local.create_event_data_store ? aws_cloudtrail_event_data_store.this[0].arn : var.cloudtrail_event_data_store_arn
}

resource "aws_cloudtrail_event_data_store" "this" {
  count = local.create_event_data_store ? 1 : 0

  name                           = var.name
  multi_region_enabled           = true
  organization_enabled           = var.cloudtrail_organization_enabled
  retention_period               = var.cloudtrail_retention_days
  termination_protection_enabled = var.cloudtrail_termination_protection
  kms_key_id                     = aws_kms_key.this.arn
  suspend                        = var.cloudtrail_audit_logs == "none"

  advanced_event_selector {
    field_selector {
      field  = "eventCategory"
      equals = ["Management"]
    }

    dynamic "field_selector" {
      for_each = contains(["read", "write"], var.cloudtrail_audit_logs) ? [var.cloudtrail_audit_logs] : []
      content {
        field  = "readOnly"
        equals = [field_selector.value == "read" ? "true" : "false"]
      }
    }
  }

  tags = local.tags
}
