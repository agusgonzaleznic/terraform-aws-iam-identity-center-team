# Applies the whole module against a mocked AWS provider: no credentials, no
# AWS calls, nothing created. Catches broken references, for_each keys and
# manifest lookups.
#
#   terraform init -backend=false && terraform test

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "eu-central-1"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_resource "aws_appsync_graphql_api" {
    defaults = {
      id   = "abcdefghijklmnopqrstuvwxyz"
      arn  = "arn:aws:appsync:eu-central-1:111122223333:apis/abcdefghijklmnopqrstuvwxyz"
      uris = { GRAPHQL = "https://example.appsync-api.eu-central-1.amazonaws.com/graphql" }
    }
  }

  mock_resource "aws_amplify_app" {
    defaults = {
      id             = "d1234567890abc"
      default_domain = "d1234567890abc.amplifyapp.com"
    }
  }

  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:eu-central-1:111122223333:key/11111111-2222-3333-4444-555555555555"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::111122223333:role/mock"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:eu-central-1:111122223333:log-group:mock"
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn = "arn:aws:lambda:eu-central-1:111122223333:function:mock"
    }
  }

  mock_resource "aws_dynamodb_table" {
    defaults = {
      arn        = "arn:aws:dynamodb:eu-central-1:111122223333:table/mock"
      stream_arn = "arn:aws:dynamodb:eu-central-1:111122223333:table/mock/stream/2026-01-01T00:00:00.000"
    }
  }

  mock_resource "aws_cognito_user_pool" {
    defaults = {
      id  = "eu-central-1_AbCdEfGhI"
      arn = "arn:aws:cognito-idp:eu-central-1:111122223333:userpool/eu-central-1_AbCdEfGhI"
    }
  }

  mock_resource "aws_sqs_queue" {
    defaults = {
      arn = "arn:aws:sqs:eu-central-1:111122223333:mock"
    }
  }

  mock_resource "aws_sns_topic" {
    defaults = {
      arn = "arn:aws:sns:eu-central-1:111122223333:mock"
    }
  }

  mock_resource "aws_sfn_state_machine" {
    defaults = {
      arn = "arn:aws:states:eu-central-1:111122223333:stateMachine:mock"
    }
  }

  mock_resource "aws_cloudtrail_event_data_store" {
    defaults = {
      arn = "arn:aws:cloudtrail:eu-central-1:111122223333:eventdatastore/11111111-2222-3333-4444-555555555555"
    }
  }
}

variables {
  idc_login_url      = "https://d-1234567890.awsapps.com/start"
  team_admin_group   = "team-admins"
  team_auditor_group = "team-auditors"
}

run "first_apply_without_saml" {
  command = apply

  assert {
    condition     = length(aws_cognito_identity_provider.idc) == 0
    error_message = "No SAML provider is expected before the metadata URL is known."
  }

  assert {
    condition     = aws_cognito_user_pool_client.web.supported_identity_providers == toset(["COGNITO"])
    error_message = "Without SAML the web client must fall back to COGNITO."
  }

  assert {
    condition     = length(aws_dynamodb_table.this) == 6
    error_message = "Expected the six tables of the upstream schema."
  }

  assert {
    condition     = length(aws_lambda_function.this) == 20
    error_message = "Expected 20 functions besides the pre token generation trigger."
  }

  assert {
    condition     = !contains(keys(aws_appsync_resolver.this), "Query.updateRequestData")
    error_message = "The resolver of the function upstream never ships must be left out."
  }

  assert {
    condition     = length(aws_appsync_resolver.this) == length(local.appsync.resolvers) - 1
    error_message = "Every other resolver of the manifest must be created."
  }

  assert {
    condition     = toset(local.appsync_admin_roles) == toset([for k, v in local.lambda_functions : aws_iam_role.lambda[k].name if length(v.api_access) > 0])
    error_message = "Resolver admin roles must be the execution role names of the functions that call the API."
  }

  assert {
    condition     = strcontains(local.appsync_templates["inline/Mutation.createRequests.req.vtl"], "\"adminRoles\", [\"team-GetPermissionSets-lambda\"")
    error_message = "Admin roles must be rendered into the resolver templates as a list of role names."
  }

  assert {
    condition     = alltrue([for t in values(local.appsync_templates) : !can(regex("__[A-Z_]+__", t))])
    error_message = "A mapping template still contains an unreplaced placeholder."
  }
}

run "everything_at_rest_uses_the_module_key" {
  command = apply

  assert {
    condition     = alltrue([for t in aws_dynamodb_table.this : t.server_side_encryption[0].kms_key_arn == aws_kms_key.this.arn])
    error_message = "Every table must be encrypted with the module's key."
  }

  assert {
    condition = alltrue(concat(
      [for g in aws_cloudwatch_log_group.lambda : g.kms_key_id == aws_kms_key.this.arn],
      [aws_cloudwatch_log_group.appsync.kms_key_id == aws_kms_key.this.arn, aws_cloudwatch_log_group.sfn.kms_key_id == aws_kms_key.this.arn],
    ))
    error_message = "Every log group must be encrypted with the module's key."
  }

  assert {
    condition     = alltrue([for f in aws_lambda_function.this : f.kms_key_arn == aws_kms_key.this.arn && f.tracing_config[0].mode == "Active" && f.dead_letter_config[0].target_arn == aws_sqs_queue.lambda_dead_letters.arn])
    error_message = "Every function must have encrypted settings, tracing and the dead-letter queue."
  }

  assert {
    condition     = aws_sns_topic.notifications.kms_master_key_id == aws_kms_key.this.arn && aws_sqs_queue.lambda_dead_letters.kms_master_key_id == aws_kms_key.this.arn
    error_message = "The topic and the dead-letter queue must be encrypted with the module's key."
  }

  assert {
    condition = alltrue([for f in ["teamgetLogs", "teamqueryLogs"] : anytrue([
      for s in local.lambda_statements[f] : contains(s.actions, "kms:Decrypt") && contains(s.actions, "kms:GenerateDataKey") && s.resources == [aws_kms_key.this.arn]
    ])])
    error_message = "The functions that query the event data store must be able to decrypt with its key."
  }
}

run "with_saml_custom_domain_and_machine_auth" {
  command = apply

  variables {
    saml_metadata_url   = "https://portal.sso.eu-central-1.amazonaws.com/saml/metadata/EXAMPLE"
    custom_domain       = "team.example.com"
    enable_machine_auth = true
  }

  assert {
    condition     = aws_cognito_user_pool_client.web.callback_urls == toset(["https://team.example.com/"])
    error_message = "The custom domain must be the redirect URL."
  }

  assert {
    condition     = aws_cognito_user_pool_client.web.supported_identity_providers == toset(["IDC"])
    error_message = "With SAML the web client must only offer the Identity Center provider."
  }

  assert {
    condition     = length(aws_cognito_user_pool_client.machine_auth) == 1
    error_message = "Machine auth client expected."
  }
}

run "existing_event_data_store" {
  command = apply

  variables {
    cloudtrail_event_data_store_arn = "arn:aws:cloudtrail:eu-central-1:111122223333:eventdatastore/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
  }

  assert {
    condition     = length(aws_cloudtrail_event_data_store.this) == 0
    error_message = "No event data store may be created when one is passed in."
  }

  assert {
    condition     = aws_lambda_function.this["teamqueryLogs"].environment[0].variables.EVENT_DATA_STORE == var.cloudtrail_event_data_store_arn
    error_message = "The log functions must query the event data store passed in."
  }

  assert {
    condition = !anytrue(flatten([for f in ["teamgetLogs", "teamqueryLogs"] : [
      for s in local.lambda_statements[f] : contains(s.actions, "kms:Decrypt")
    ]]))
    error_message = "The module must not grant its own key for an event data store passed in."
  }
}
