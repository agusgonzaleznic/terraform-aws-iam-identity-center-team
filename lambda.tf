# The Lambda functions of the upstream Amplify backend, deployed from the zips
# in lambda/dist/ (built by tools/build-lambdas.py from lambda/src/).
#
# Settings follow each function's upstream CloudFormation template. Three things
# differ on purpose: IAM statements name the exact tables instead of upstream's
# "table/Settings-*" style wildcards, each function gets a log group with a
# retention period, and the three Node.js functions run nodejs24.x where upstream
# has nodejs22.x (deprecated on 30 May 2027; their handlers are all async, which
# Node.js 24 requires). On top of upstream, the functions get tracing, a dead-letter
# queue and environment variables encrypted with the module's key.

locals {
  # The folder name upstream gives this function. Not a secret.
  pre_token_generation = "team06dbb7fcPreTokenGeneration" # checkov:skip=CKV_SECRET_6:an upstream folder name

  # api_access lists the GraphQL root types a function may call with IAM auth.
  lambda_functions = {
    team06dbb7fcPreTokenGeneration = { short_name = "PreTokenGeneration", runtime = "python3.13", handler = "index.handler", timeout = 120, api_access = [] }
    teamGetPermissionSets          = { short_name = "GetPermissionSets", runtime = "python3.13", handler = "index.handler", timeout = 300, api_access = ["Query", "Mutation"] }
    teamListGroups                 = { short_name = "ListGroups", runtime = "python3.13", handler = "index.handler", timeout = 120, api_access = [] }
    teamNotifications              = { short_name = "Notifications", runtime = "python3.13", handler = "index.lambda_handler", timeout = 120, api_access = [] }
    teamPublishOUs                 = { short_name = "PublishOUs", runtime = "python3.13", handler = "index.handler", timeout = 300, api_access = ["Query", "Mutation"] }
    teamRouter                     = { short_name = "Router", runtime = "python3.13", handler = "index.handler", timeout = 120, api_access = ["Query", "Mutation", "Subscription"] }
    teamStatus                     = { short_name = "Status", runtime = "nodejs24.x", handler = "index.handler", timeout = 25, api_access = ["Query", "Mutation", "Subscription"] }
    teamgetAccounts                = { short_name = "getAccounts", runtime = "python3.13", handler = "index.handler", timeout = 120, api_access = [] }
    teamgetEntitlement             = { short_name = "getEntitlement", runtime = "python3.13", handler = "index.handler", timeout = 300, api_access = ["Query", "Mutation", "Subscription"] }
    teamgetIdCGroups               = { short_name = "getIdCGroups", runtime = "python3.13", handler = "index.handler", timeout = 120, api_access = [] }
    teamgetLogs                    = { short_name = "getLogs", runtime = "nodejs24.x", handler = "index.handler", timeout = 250, api_access = ["Query", "Mutation", "Subscription"] }
    teamgetMgmtAccountDetails      = { short_name = "getMgmtAccountDetails", runtime = "python3.13", handler = "index.handler", timeout = 25, api_access = [] }
    teamgetOU                      = { short_name = "getOU", runtime = "python3.13", handler = "index.handler", timeout = 120, api_access = [] }
    teamgetOUAccounts              = { short_name = "getOUAccounts", runtime = "python3.13", handler = "index.handler", timeout = 30, api_access = [] }
    teamgetOUs                     = { short_name = "getOUs", runtime = "python3.13", handler = "index.handler", timeout = 120, api_access = [] }
    teamgetPermissions             = { short_name = "getPermissions", runtime = "python3.13", handler = "index.handler", timeout = 120, api_access = [] }
    teamgetUserPolicy              = { short_name = "getUserPolicy", runtime = "python3.13", handler = "index.handler", timeout = 25, api_access = [] }
    teamgetUsers                   = { short_name = "getUsers", runtime = "python3.13", handler = "index.handler", timeout = 120, api_access = ["Query"] }
    teaminvalidateOUCache          = { short_name = "invalidateOUCache", runtime = "python3.13", handler = "index.handler", timeout = 30, api_access = [] }
    teamqueryLogs                  = { short_name = "queryLogs", runtime = "nodejs24.x", handler = "index.handler", timeout = 250, api_access = [] }
    teamvalidateRequest            = { short_name = "validateRequest", runtime = "python3.13", handler = "index.handler", timeout = 30, api_access = [] }
  }

  lambda_names      = { for k, v in local.lambda_functions : k => "${var.name}-${v.short_name}" }
  lambda_role_names = { for k, v in local.lambda_names : k => "${v}-lambda" }
  lambda_arns       = { for k, v in local.lambda_names : k => "arn:${local.partition}:lambda:${local.region}:${local.account_id}:function:${v}" }

  # Every function but the pre token generation trigger, which the user pool
  # needs, so it is declared on its own with its own policy.
  lambda_functions_except_pre_token = { for k, v in local.lambda_functions : k => v if k != local.pre_token_generation }

  table_names = { for k, v in aws_dynamodb_table.this : k => v.name }
  table_arns  = { for k, v in aws_dynamodb_table.this : k => v.arn }

  # Environment of every function except the pre token generation trigger,
  # which is declared on its own below.
  lambda_api_environment = {
    API_TEAM_GRAPHQLAPIIDOUTPUT       = aws_appsync_graphql_api.this.id
    API_TEAM_GRAPHQLAPIENDPOINTOUTPUT = aws_appsync_graphql_api.this.uris["GRAPHQL"]
  }
  lambda_environment = {
    teamGetPermissionSets = merge(local.lambda_api_environment, { ACCOUNT_ID = local.account_id })
    teamListGroups        = {}
    teamNotifications     = { SETTINGS_TABLE_NAME = local.table_names["Settings"] }
    teamPublishOUs        = local.lambda_api_environment
    teamRouter = merge(local.lambda_api_environment, {
      POLICY_TABLE_NAME            = local.table_names["Eligibility"]
      SETTINGS_TABLE_NAME          = local.table_names["Settings"]
      APPROVER_TABLE_NAME          = local.table_names["Approvers"]
      REQUESTS_TABLE_NAME          = local.table_names["requests"]
      NOTIFICATION_TOPIC_ARN       = aws_sns_topic.notifications.arn
      GRANT_SM                     = aws_sfn_state_machine.this["grant"].arn
      REVOKE_SM                    = aws_sfn_state_machine.this["revoke"].arn
      REJECT_SM                    = aws_sfn_state_machine.this["reject"].arn
      SCHEDULE_SM                  = aws_sfn_state_machine.this["schedule"].arn
      APPROVAL_SM                  = aws_sfn_state_machine.this["approval"].arn
      SSO_LOGIN_URL                = var.idc_login_url
      AUTH_TEAM06DBB7FC_USERPOOLID = aws_cognito_user_pool.this.id
      FN_TEAMSTATUS_ARN            = local.lambda_arns["teamStatus"]
      FN_TEAMNOTIFICATIONS_ARN     = local.lambda_arns["teamNotifications"]
    })
    teamStatus      = local.lambda_api_environment
    teamgetAccounts = { ACCOUNT_ID = local.account_id }
    teamgetEntitlement = merge(local.lambda_api_environment, {
      ACCOUNT_ID          = local.account_id
      POLICY_TABLE_NAME   = local.table_names["Eligibility"]
      SETTINGS_TABLE_NAME = local.table_names["Settings"]
    })
    teamgetIdCGroups = {}
    teamgetLogs = {
      EVENT_DATA_STORE                  = local.event_data_store_arn
      API_AWSPIM_GRAPHQLAPIIDOUTPUT     = aws_appsync_graphql_api.this.id
      API_TEAM_GRAPHQLAPIENDPOINTOUTPUT = aws_appsync_graphql_api.this.uris["GRAPHQL"]
      SESSIONS_TABLE_NAME               = local.table_names["sessions"]
    }
    teamgetMgmtAccountDetails = {}
    teamgetOU                 = {}
    teamgetOUAccounts = {
      CACHE_TABLE_NAME = local.table_names["OUAccountsCache"]
      CACHE_TTL        = tostring(var.ou_cache_ttl)
      ACCOUNT_ID       = local.account_id
    }
    teamgetOUs         = { FUNCTION_TEAMPUBLISHOUS_NAME = local.lambda_names["teamPublishOUs"] }
    teamgetPermissions = { ACCOUNT_ID = local.account_id, FUNCTION_TEAMGETPERMISSIONSETS_NAME = local.lambda_names["teamGetPermissionSets"] }
    teamgetUserPolicy  = { FUNCTION_TEAMGETENTITLEMENT_NAME = local.lambda_names["teamgetEntitlement"] }
    teamgetUsers = {
      API_AWSPIM_GRAPHQLAPIIDOUTPUT     = aws_appsync_graphql_api.this.id
      API_TEAM_GRAPHQLAPIENDPOINTOUTPUT = aws_appsync_graphql_api.this.uris["GRAPHQL"]
    }
    teaminvalidateOUCache = { CACHE_TABLE_NAME = local.table_names["OUAccountsCache"] }
    teamqueryLogs         = { EVENT_DATA_STORE = local.event_data_store_arn }
    teamvalidateRequest   = { ELIGIBILITY_TABLE_NAME = local.table_names["Eligibility"] }
  }

  # Statement sets several functions share.
  iam_organizations_read = { actions = ["organizations:Describe*", "organizations:List*"], resources = ["*"] }
  iam_permission_sets_read = {
    actions = [
      "sso:DescribePermissionSet",
      "sso:ListPermissionSets",
      "sso:ListInstances",
      "sso:ListTagsForResource",
      "sso:ListPermissionSetsProvisionedToAccount",
      "organizations:DescribeOrganization",
    ]
    resources = ["*"]
  }
  iam_stream_read = ["dynamodb:DescribeStream", "dynamodb:GetRecords", "dynamodb:GetShardIterator", "dynamodb:ListStreams"]
  iam_invoke      = ["lambda:Get*", "lambda:List*", "lambda:Invoke*"]

  # CloudTrail Lake lets a principal run queries on, or read the results of, an
  # encrypted event data store only if it may decrypt with the store's key. The
  # module knows the key only of the store it creates.
  iam_event_data_store_key = local.create_event_data_store ? [{ actions = ["kms:Decrypt", "kms:GenerateDataKey"], resources = [aws_kms_key.this.arn] }] : []

  # IAM statements per function, beyond logging and API access.
  lambda_statements = {
    teamGetPermissionSets = [local.iam_permission_sets_read]
    teamListGroups        = [{ actions = ["identitystore:ListGroupMemberships", "sso:ListInstances"], resources = ["*"] }]
    teamNotifications = [
      { actions = ["dynamodb:GetItem"], resources = [local.table_arns["Settings"]] },
      { actions = ["ses:SendEmail"], resources = ["*"] },
      { actions = ["sns:Publish"], resources = [aws_sns_topic.notifications.arn] },
    ]
    teamPublishOUs = [local.iam_organizations_read]
    teamRouter = [
      { actions = ["dynamodb:GetItem"], resources = [local.table_arns["Eligibility"], local.table_arns["Settings"], local.table_arns["Approvers"]] },
      { actions = local.iam_stream_read, resources = [aws_dynamodb_table.this["requests"].stream_arn] },
      { actions = ["states:StartExecution"], resources = [for sm in aws_sfn_state_machine.this : sm.arn] },
      {
        actions = [
          "cognito-idp:Describe*",
          "cognito-idp:AdminGetDevice",
          "cognito-idp:AdminGetUser",
          "cognito-idp:AdminList*",
          "cognito-idp:List*",
        ]
        resources = [aws_cognito_user_pool.this.arn]
      },
      {
        actions = [
          "identitystore:ListUsers",
          "identitystore:GetUserId",
          "identitystore:DescribeUser",
          "identitystore:ListGroupMembershipsForMember",
          "identitystore:ListGroupMemberships",
          "sso:ListInstances",
          "sso:DescribePermissionSet",
        ]
        resources = ["*"]
      },
      local.iam_organizations_read,
    ]
    teamStatus      = []
    teamgetAccounts = [local.iam_organizations_read]
    teamgetEntitlement = [
      { actions = ["dynamodb:GetItem"], resources = [local.table_arns["Eligibility"], local.table_arns["Settings"]] },
      local.iam_organizations_read,
    ]
    teamgetIdCGroups = [{ actions = ["identitystore:ListGroups", "sso:ListInstances"], resources = ["*"] }]
    teamgetLogs = concat([
      { actions = local.iam_stream_read, resources = [aws_dynamodb_table.this["sessions"].stream_arn] },
      { actions = ["cloudtrail:DescribeQuery", "cloudtrail:StartQuery", "cloudtrail:GetQueryResults"], resources = [local.event_data_store_arn] },
    ], local.iam_event_data_store_key)
    teamgetMgmtAccountDetails = [local.iam_permission_sets_read]
    teamgetOU                 = [local.iam_organizations_read]
    teamgetOUAccounts = [
      { actions = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem"], resources = [local.table_arns["OUAccountsCache"]] },
      { actions = ["organizations:DescribeOrganization", "organizations:ListAccountsForParent"], resources = ["*"] },
    ]
    teamgetOUs = [
      local.iam_organizations_read,
      { actions = local.iam_invoke, resources = [local.lambda_arns["teamPublishOUs"]] },
    ]
    teamgetPermissions = [
      local.iam_permission_sets_read,
      { actions = local.iam_invoke, resources = [local.lambda_arns["teamGetPermissionSets"]] },
    ]
    teamgetUserPolicy     = [{ actions = local.iam_invoke, resources = [local.lambda_arns["teamgetEntitlement"]] }]
    teamgetUsers          = [{ actions = ["identitystore:ListUsers", "sso:ListInstances"], resources = ["*"] }]
    teaminvalidateOUCache = [{ actions = ["dynamodb:DeleteItem"], resources = [local.table_arns["OUAccountsCache"]] }]
    teamqueryLogs         = concat([{ actions = ["cloudtrail:GetQueryResults"], resources = [local.event_data_store_arn] }], local.iam_event_data_store_key)
    teamvalidateRequest = [
      { actions = ["dynamodb:GetItem", "dynamodb:Query"], resources = [local.table_arns["Eligibility"]] },
      { actions = ["organizations:ListParents"], resources = ["*"] },
    ]
  }
}

# Events of asynchronous invocations that failed every retry (three functions
# start another one that way: OUs, permission sets, entitlements), and stream
# records the router or the log collector could not process. Anything arriving
# here is a request or a session that was not handled: alarm on it.
resource "aws_sqs_queue" "lambda_dead_letters" {
  name                      = "${var.name}-lambda-dead-letters"
  kms_master_key_id         = aws_kms_key.this.arn
  message_retention_seconds = 1209600
  tags                      = local.tags
}

resource "aws_cloudwatch_log_group" "lambda" {
  for_each = local.lambda_names

  name              = "/aws/lambda/${each.value}"
  kms_key_id        = aws_kms_key.this.arn
  retention_in_days = var.log_retention_in_days
  tags              = local.tags
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda" {
  for_each = local.lambda_role_names

  name               = each.value
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
  tags               = local.tags
}

data "aws_iam_policy_document" "lambda" {
  for_each = local.lambda_functions_except_pre_token

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.lambda[each.key].arn}:*"]
  }

  statement {
    sid       = "Tracing"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }

  statement {
    sid       = "DeadLetters"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.lambda_dead_letters.arn]
  }

  dynamic "statement" {
    for_each = length(each.value.api_access) > 0 ? [each.value.api_access] : []
    content {
      sid       = "GraphQL"
      actions   = ["appsync:GraphQL"]
      resources = [for t in statement.value : "${aws_appsync_graphql_api.this.arn}/types/${t}/*"]
    }
  }

  dynamic "statement" {
    for_each = local.lambda_statements[each.key]
    content {
      actions   = statement.value.actions
      resources = statement.value.resources
    }
  }
}

resource "aws_iam_role_policy" "lambda" {
  for_each = local.lambda_functions_except_pre_token

  name   = "function"
  role   = aws_iam_role.lambda[each.key].id
  policy = data.aws_iam_policy_document.lambda[each.key].json
}

# Declared apart from the others, like the function: Lambda checks the
# dead-letter permission when it creates a function, and the other policies
# need the API, which needs the user pool, which needs this function.
data "aws_iam_policy_document" "pre_token_generation" {
  #checkov:skip=CKV_AWS_356:Upstream grants these Identity Center reads on every resource.

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.lambda[local.pre_token_generation].arn}:*"]
  }

  statement {
    sid       = "Tracing"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }

  statement {
    sid       = "DeadLetters"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.lambda_dead_letters.arn]
  }

  statement {
    actions   = ["dynamodb:GetItem"]
    resources = [local.table_arns["Settings"]]
  }

  statement {
    actions   = ["identitystore:GetUserId", "identitystore:GetGroupId", "identitystore:ListGroupMembershipsForMember", "sso:ListInstances"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "pre_token_generation" {
  name   = "function"
  role   = aws_iam_role.lambda[local.pre_token_generation].id
  policy = data.aws_iam_policy_document.pre_token_generation.json
}

resource "aws_lambda_function" "this" {
  for_each = local.lambda_functions_except_pre_token

  #checkov:skip=CKV_AWS_115:Reserving concurrency for 21 functions can exceed a new account's quota and would throttle sign-in.
  #checkov:skip=CKV_AWS_117:The functions only call AWS APIs. A VPC would add NAT or endpoints and protect nothing.
  #checkov:skip=CKV_AWS_272:Code signing needs a signing profile and signed zips, which the caller would have to own.

  function_name    = local.lambda_names[each.key]
  role             = aws_iam_role.lambda[each.key].arn
  runtime          = each.value.runtime
  handler          = each.value.handler
  timeout          = each.value.timeout
  architectures    = ["arm64"]
  filename         = "${path.module}/lambda/dist/${each.key}.zip"
  source_code_hash = filebase64sha256("${path.module}/lambda/dist/${each.key}.zip")
  kms_key_arn      = aws_kms_key.this.arn

  tracing_config {
    mode = "Active"
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.lambda_dead_letters.arn
  }

  environment {
    variables = merge({ ENV = var.name, REGION = local.region }, local.lambda_environment[each.key])
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.lambda, aws_iam_role_policy.lambda]
}

# Declared apart from the others: the user pool needs this function, and the
# others need the API, which needs the user pool.
resource "aws_lambda_function" "pre_token_generation" {
  #checkov:skip=CKV_AWS_115:Reserving concurrency for 21 functions can exceed a new account's quota and would throttle sign-in.
  #checkov:skip=CKV_AWS_117:The functions only call AWS APIs. A VPC would add NAT or endpoints and protect nothing.
  #checkov:skip=CKV_AWS_272:Code signing needs a signing profile and signed zips, which the caller would have to own.

  function_name    = local.lambda_names[local.pre_token_generation]
  role             = aws_iam_role.lambda[local.pre_token_generation].arn
  runtime          = local.lambda_functions[local.pre_token_generation].runtime
  handler          = local.lambda_functions[local.pre_token_generation].handler
  timeout          = local.lambda_functions[local.pre_token_generation].timeout
  architectures    = ["arm64"]
  filename         = "${path.module}/lambda/dist/${local.pre_token_generation}.zip"
  source_code_hash = filebase64sha256("${path.module}/lambda/dist/${local.pre_token_generation}.zip")
  kms_key_arn      = aws_kms_key.this.arn

  tracing_config {
    mode = "Active"
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.lambda_dead_letters.arn
  }

  environment {
    variables = {
      ENV                 = var.name
      REGION              = local.region
      SETTINGS_TABLE_NAME = local.table_names["Settings"]
      TEAM_ADMIN_GROUP    = var.team_admin_group
      TEAM_AUDITOR_GROUP  = var.team_auditor_group
    }
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.lambda, aws_iam_role_policy.pre_token_generation]
}

# The router reacts to every change of a request; the log collector to every
# new session record.

resource "aws_lambda_event_source_mapping" "router_requests" {
  event_source_arn               = aws_dynamodb_table.this["requests"].stream_arn
  function_name                  = aws_lambda_function.this["teamRouter"].arn
  starting_position              = "LATEST"
  batch_size                     = 10
  bisect_batch_on_function_error = true
  maximum_retry_attempts         = 3

  # A record that fails every retry is kept, not dropped.
  destination_config {
    on_failure {
      destination_arn = aws_sqs_queue.lambda_dead_letters.arn
    }
  }

  depends_on = [aws_iam_role_policy.lambda]
}

resource "aws_lambda_event_source_mapping" "get_logs_sessions" {
  event_source_arn               = aws_dynamodb_table.this["sessions"].stream_arn
  function_name                  = aws_lambda_function.this["teamgetLogs"].arn
  starting_position              = "LATEST"
  batch_size                     = 100
  bisect_batch_on_function_error = true
  maximum_retry_attempts         = 3

  destination_config {
    on_failure {
      destination_arn = aws_sqs_queue.lambda_dead_letters.arn
    }
  }

  filter_criteria {
    filter {
      pattern = jsonencode({ eventName = ["INSERT"] })
    }
  }

  depends_on = [aws_iam_role_policy.lambda]
}
