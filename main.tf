data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.region

  app_host = coalesce(var.custom_domain, "${aws_amplify_branch.main.branch_name}.${aws_amplify_app.this.default_domain}")
  app_url  = "https://${local.app_host}/"

  tags = merge({ Application = "iam-identity-center-team" }, var.tags)
}
