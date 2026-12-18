# The GraphQL API. Upstream describes it with an Amplify schema that the Amplify
# CLI expands at deploy time. tools/sync-upstream.sh runs the same expansion
# offline and stores the result in appsync/:
#
#   schema.graphql   the compiled schema
#   templates/       every VTL mapping template, with __TOKEN__ placeholders
#   manifest.json    tables, data sources, pipeline functions and resolvers

locals {
  appsync = jsondecode(file("${path.module}/appsync/manifest.json"))

  # Lambda data sources of functions that do not exist are left out, together
  # with the resolvers that use them. Upstream's schema points
  # Query.updateRequestData at a "teamupdateRequest" function it never ships.
  appsync_data_sources = {
    for k, v in local.appsync.data_sources : k => v
    if v.type != "AWS_LAMBDA" || contains(keys(local.lambda_functions), try(v.function, ""))
  }
  appsync_functions = {
    for k, v in local.appsync.functions : k => v
    if contains(keys(local.appsync_data_sources), v.data_source)
  }
  appsync_resolvers = {
    for k, v in local.appsync.resolvers : k => v
    if alltrue([for f in v.functions : contains(keys(local.appsync_functions), f)])
  }

  # The generated resolvers let a caller signed with IAM skip the per-record
  # owner and group checks when its identity is ":assumed-role/<name>/" for one
  # of these role names. These are the execution roles of the functions that
  # call the API, as Amplify grants them upstream.
  appsync_admin_roles = [for k, v in local.lambda_functions : local.lambda_role_names[k] if length(v.api_access) > 0]

  appsync_templates = {
    for f in fileset("${path.module}/appsync/templates", "**/*.vtl") : f => replace(replace(replace(replace(replace(replace(replace(replace(
      file("${path.module}/appsync/templates/${f}"),
      "__API_ID__", aws_appsync_graphql_api.this.id),
      "__PARTITION__", local.partition),
      "__ACCOUNT_ID__", local.account_id),
      "__AUTH_ROLE_NAME__", aws_iam_role.identity_pool["auth"].name),
      "__UNAUTH_ROLE_NAME__", aws_iam_role.identity_pool["unauth"].name),
      "__IDENTITY_POOL_ID__", aws_cognito_identity_pool.this.id),
      "__ADMIN_ROLES__", jsonencode(local.appsync_admin_roles)),
    "__TABLE_PREFIX__", "${var.name}-")
  }
}

resource "aws_appsync_graphql_api" "this" {
  name                = var.name
  authentication_type = "AMAZON_COGNITO_USER_POOLS"
  schema              = file("${path.module}/appsync/schema.graphql")
  xray_enabled        = true

  # The app sends fixed queries. Nobody needs to ask the API for its schema.
  introspection_config = "DISABLED"

  user_pool_config {
    aws_region     = local.region
    default_action = "ALLOW"
    user_pool_id   = aws_cognito_user_pool.this.id
  }

  additional_authentication_provider {
    authentication_type = "AWS_IAM"
  }

  log_config {
    cloudwatch_logs_role_arn = aws_iam_role.appsync_logs.arn
    field_log_level          = "ERROR"
    exclude_verbose_content  = true
  }

  tags = local.tags
}

# The log group name is fixed by AppSync and contains the API id, so the group
# is created after the API. AppSync writes nothing before the first request.
resource "aws_cloudwatch_log_group" "appsync" {
  name              = "/aws/appsync/apis/${aws_appsync_graphql_api.this.id}"
  kms_key_id        = aws_kms_key.this.arn
  retention_in_days = var.log_retention_in_days
  tags              = local.tags
}

# The API needs the logging role before it exists, so that role can only be
# tied to this account's APIs. The data source role is tied to this one API:
# another API in the account cannot be given it.
data "aws_iam_policy_document" "appsync_logs_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["appsync.amazonaws.com"]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:${local.partition}:appsync:${local.region}:${local.account_id}:apis/*"]
    }
  }
}

data "aws_iam_policy_document" "appsync_data_sources_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["appsync.amazonaws.com"]
    }

    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_appsync_graphql_api.this.arn]
    }
  }
}

resource "aws_iam_role" "appsync_logs" {
  name               = "${var.name}-appsync-logs"
  assume_role_policy = data.aws_iam_policy_document.appsync_logs_assume.json
  tags               = local.tags
}

# No logs:CreateLogGroup: the group is the encrypted one declared above, and
# AppSync must not be able to create a plain one first.
data "aws_iam_policy_document" "appsync_logs" {
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.appsync.arn}:*"]
  }
}

resource "aws_iam_role_policy" "appsync_logs" {
  name   = "logs"
  role   = aws_iam_role.appsync_logs.id
  policy = data.aws_iam_policy_document.appsync_logs.json
}

resource "aws_iam_role" "appsync_data_sources" {
  name               = "${var.name}-appsync-data-sources"
  assume_role_policy = data.aws_iam_policy_document.appsync_data_sources_assume.json
  tags               = local.tags
}

data "aws_iam_policy_document" "appsync_data_sources" {
  statement {
    sid = "Tables"
    actions = [
      "dynamodb:BatchGetItem",
      "dynamodb:BatchWriteItem",
      "dynamodb:PutItem",
      "dynamodb:DeleteItem",
      "dynamodb:GetItem",
      "dynamodb:Scan",
      "dynamodb:Query",
      "dynamodb:UpdateItem",
      "dynamodb:ConditionCheckItem",
      "dynamodb:DescribeTable",
      "dynamodb:GetRecords",
      "dynamodb:GetShardIterator",
    ]
    resources = flatten([for t in aws_dynamodb_table.this : [t.arn, "${t.arn}/*"]])
  }

  statement {
    sid     = "Functions"
    actions = ["lambda:InvokeFunction"]
    resources = flatten([
      for k, v in local.appsync_data_sources : [aws_lambda_function.this[v.function].arn, "${aws_lambda_function.this[v.function].arn}:*"]
      if v.type == "AWS_LAMBDA"
    ])
  }
}

resource "aws_iam_role_policy" "appsync_data_sources" {
  name   = "data-sources"
  role   = aws_iam_role.appsync_data_sources.id
  policy = data.aws_iam_policy_document.appsync_data_sources.json
}

resource "aws_appsync_datasource" "this" {
  for_each = local.appsync_data_sources

  api_id           = aws_appsync_graphql_api.this.id
  name             = each.key
  type             = each.value.type
  service_role_arn = each.value.type == "NONE" ? null : aws_iam_role.appsync_data_sources.arn

  dynamic "dynamodb_config" {
    for_each = each.value.type == "AMAZON_DYNAMODB" ? [each.value.table] : []
    content {
      table_name = aws_dynamodb_table.this[dynamodb_config.value].name
      region     = local.region
    }
  }

  dynamic "lambda_config" {
    for_each = each.value.type == "AWS_LAMBDA" ? [each.value.function] : []
    content {
      function_arn = aws_lambda_function.this[lambda_config.value].arn
    }
  }

  depends_on = [aws_iam_role_policy.appsync_data_sources]
}

resource "aws_appsync_function" "this" {
  for_each = local.appsync_functions

  api_id                    = aws_appsync_graphql_api.this.id
  name                      = each.key
  data_source               = aws_appsync_datasource.this[each.value.data_source].name
  function_version          = each.value.function_version
  request_mapping_template  = local.appsync_templates[each.value.request_template]
  response_mapping_template = local.appsync_templates[each.value.response_template]
}

# Upgrades from v0.5.0 and earlier, compiled with transformer 1.8.7. Each of these functions keeps
# its data source and templates under the new name, so the upgrade renames them in place (the name
# is not a replacing attribute) and then moves each resolver to its new pipeline in one update.
# Without them, a removed function would be deleted before the resolvers that use it are updated.
moved {
  from = aws_appsync_function.this["MutationcreateRequestsinit0Function"]
  to   = aws_appsync_function.this["MutationcreateRequestsinit1Function"]
}

moved {
  from = aws_appsync_function.this["MutationupdateRequestsinit0Function"]
  to   = aws_appsync_function.this["MutationupdateRequestsinit1Function"]
}

moved {
  from = aws_appsync_function.this["MutationcreateApproversinit0Function"]
  to   = aws_appsync_function.this["MutationcreateApproversinit1Function"]
}

moved {
  from = aws_appsync_function.this["MutationupdateApproversinit0Function"]
  to   = aws_appsync_function.this["MutationupdateApproversinit1Function"]
}

moved {
  from = aws_appsync_function.this["MutationcreateEligibilityinit0Function"]
  to   = aws_appsync_function.this["MutationcreateEligibilityinit1Function"]
}

moved {
  from = aws_appsync_function.this["MutationupdateEligibilityinit0Function"]
  to   = aws_appsync_function.this["MutationupdateEligibilityinit1Function"]
}

moved {
  from = aws_appsync_function.this["MutationcreateSettingsinit0Function"]
  to   = aws_appsync_function.this["MutationcreateSettingsinit1Function"]
}

moved {
  from = aws_appsync_function.this["MutationupdateSettingsinit0Function"]
  to   = aws_appsync_function.this["MutationupdateSettingsinit1Function"]
}

moved {
  from = aws_appsync_function.this["MutationcreateSessionsinit0Function"]
  to   = aws_appsync_function.this["MutationcreateSharedinit0Function"]
}

moved {
  from = aws_appsync_function.this["MutationupdateSessionsinit0Function"]
  to   = aws_appsync_function.this["MutationupdateSharedinit0Function"]
}

resource "aws_appsync_resolver" "this" {
  for_each = local.appsync_resolvers

  api_id            = aws_appsync_graphql_api.this.id
  type              = each.value.type
  field             = each.value.field
  kind              = "PIPELINE"
  request_template  = local.appsync_templates[each.value.request_template]
  response_template = local.appsync_templates[each.value.response_template]

  pipeline_config {
    functions = [for f in each.value.functions : aws_appsync_function.this[f].function_id]
  }
}
