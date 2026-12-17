# The five workflows that drive a request: approval, schedule, grant, revoke
# and reject. Definitions are upstream's, unmodified (stepfunctions/*.asl.json);
# everything they need at run time arrives in the execution input the router
# function builds.

locals {
  state_machines = {
    approval = "Approval"
    schedule = "Schedule"
    grant    = "Grant"
    revoke   = "Revoke"
    reject   = "Reject"
  }

  sfn_log_group_name = "/aws/vendedlogs/states/${var.name}"

  sfn_requests_table = [local.table_arns["requests"]]
  sfn_functions      = [local.lambda_arns["teamNotifications"], local.lambda_arns["teamStatus"]]
  sfn_events_rule    = ["arn:${local.partition}:events:${local.region}:${local.account_id}:rule/StepFunctionsGetEventsForStepFunctionsExecutionRule"]

  # Statements per state machine, beyond log delivery and invoking the status
  # and notification functions. The iam:* actions are upstream's: Identity
  # Center needs them when an assignment is made from the management account.
  sfn_statements = {
    approval = [
      { actions = ["ses:SendEmail"], resources = ["*"] },
      { actions = ["sns:Publish"], resources = [aws_sns_topic.notifications.arn] },
      { actions = ["dynamodb:UpdateItem", "dynamodb:GetItem"], resources = local.sfn_requests_table },
    ]
    schedule = [
      { actions = ["events:PutTargets", "events:PutRule", "events:DescribeRule"], resources = local.sfn_events_rule },
      { actions = ["ses:SendEmail"], resources = ["*"] },
      { actions = ["sns:Publish"], resources = [aws_sns_topic.notifications.arn] },
      { actions = ["dynamodb:UpdateItem", "dynamodb:GetItem"], resources = local.sfn_requests_table },
      { actions = ["states:StartExecution"], resources = [local.sfn_arns["grant"]] },
    ]
    grant = [
      { actions = ["events:PutTargets", "events:PutRule", "events:DescribeRule"], resources = local.sfn_events_rule },
      { actions = ["sso:CreateAccountAssignment"], resources = ["*"] },
      { actions = ["dynamodb:UpdateItem"], resources = local.sfn_requests_table },
      { actions = ["states:StartExecution"], resources = [local.sfn_arns["revoke"]] },
      { actions = ["iam:Get*", "iam:List*", "iam:CreateRole", "iam:DeleteRole", "iam:DetachRolePolicy", "iam:AttachRolePolicy", "iam:PutRolePolicy"], resources = ["*"] },
    ]
    revoke = [
      { actions = ["ses:SendEmail"], resources = ["*"] },
      { actions = ["sns:Publish"], resources = [aws_sns_topic.notifications.arn] },
      { actions = ["sso:DeleteAccountAssignment"], resources = ["*"] },
      { actions = ["dynamodb:UpdateItem", "dynamodb:GetItem"], resources = local.sfn_requests_table },
      { actions = ["iam:Get*", "iam:List*", "iam:CreateRole", "iam:DeleteRole", "iam:DetachRolePolicy"], resources = ["*"] },
    ]
    reject = [
      { actions = ["ses:SendEmail"], resources = ["*"] },
      { actions = ["sns:Publish"], resources = [aws_sns_topic.notifications.arn] },
    ]
  }

  sfn_names = { for k, v in local.state_machines : k => "${var.name}-${v}" }
  sfn_arns  = { for k, v in local.sfn_names : k => "arn:${local.partition}:states:${local.region}:${local.account_id}:stateMachine:${v}" }
}

data "aws_iam_policy_document" "sfn_logs_key" {
  statement {
    sid       = "Account"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
  }

  statement {
    sid       = "CloudWatchLogs"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["logs.${local.region}.amazonaws.com"]
    }

    condition {
      test     = "ArnEquals"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:${local.sfn_log_group_name}"]
    }
  }
}

resource "aws_kms_key" "sfn_logs" {
  description             = "${var.name}: Step Functions execution logs"
  enable_key_rotation     = true
  deletion_window_in_days = 20
  policy                  = data.aws_iam_policy_document.sfn_logs_key.json
  tags                    = local.tags
}

resource "aws_kms_alias" "sfn_logs" {
  name          = "alias/${var.name}-sfn-logs"
  target_key_id = aws_kms_key.sfn_logs.key_id
}

resource "aws_cloudwatch_log_group" "sfn" {
  name              = local.sfn_log_group_name
  kms_key_id        = aws_kms_key.sfn_logs.arn
  retention_in_days = 14
  tags              = local.tags
}

data "aws_iam_policy_document" "sfn_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["states.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "sfn" {
  for_each = local.sfn_names

  name               = "${each.value}-sfn"
  assume_role_policy = data.aws_iam_policy_document.sfn_assume.json
  tags               = local.tags
}

data "aws_iam_policy_document" "sfn" {
  for_each = local.state_machines

  statement {
    sid = "LogDelivery"
    actions = [
      "logs:CreateLogDelivery",
      "logs:GetLogDelivery",
      "logs:UpdateLogDelivery",
      "logs:DeleteLogDelivery",
      "logs:ListLogDeliveries",
      "logs:PutResourcePolicy",
      "logs:DescribeResourcePolicies",
      "logs:DescribeLogGroups",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "Tracing"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords", "xray:GetSamplingRules", "xray:GetSamplingTargets"]
    resources = ["*"]
  }

  statement {
    sid       = "Functions"
    actions   = ["lambda:InvokeFunction"]
    resources = local.sfn_functions
  }

  dynamic "statement" {
    for_each = local.sfn_statements[each.key]
    content {
      actions   = statement.value.actions
      resources = statement.value.resources
    }
  }
}

resource "aws_iam_role_policy" "sfn" {
  for_each = local.state_machines

  name   = "state-machine"
  role   = aws_iam_role.sfn[each.key].id
  policy = data.aws_iam_policy_document.sfn[each.key].json
}

resource "aws_sfn_state_machine" "this" {
  for_each = local.state_machines

  name       = local.sfn_names[each.key]
  role_arn   = aws_iam_role.sfn[each.key].arn
  definition = file("${path.module}/stepfunctions/${each.key}.asl.json")

  logging_configuration {
    log_destination        = "${aws_cloudwatch_log_group.sfn.arn}:*"
    include_execution_data = true
    level                  = "ALL"
  }

  tracing_configuration {
    enabled = true
  }

  tags = local.tags

  depends_on = [aws_iam_role_policy.sfn]
}
