output "app_url" {
  description = "URL of the TEAM web app."
  value       = local.app_url
}

output "saml_application" {
  description = "Values for the IAM Identity Center SAML application that fronts TEAM. Map the Subject to $${user:subject} (format persistent) and add an attribute Email = $${user:email} (format basic)."
  value = {
    start_url = "https://${local.cognito_domain}/authorize?client_id=${aws_cognito_user_pool_client.web.id}&response_type=code&scope=${join("+", sort(local.oauth_scopes))}&redirect_uri=${local.app_url}&idp_identifier=team"
    acs_url   = "https://${local.cognito_domain}/saml2/idpresponse"
    audience  = "urn:amazon:cognito:sp:${aws_cognito_user_pool.this.id}"
  }
}

output "frontend" {
  description = "What tools/deploy-frontend.sh needs to build and publish the web app: the Amplify app and branch, src/aws-exports.js and src/parameters.json."
  value = {
    amplify_app_id = aws_amplify_app.this.id
    amplify_branch = aws_amplify_branch.main.branch_name
    region         = local.region

    aws_exports = {
      aws_project_region                  = local.region
      aws_cognito_identity_pool_id        = aws_cognito_identity_pool.this.id
      aws_cognito_region                  = local.region
      aws_user_pools_id                   = aws_cognito_user_pool.this.id
      aws_user_pools_web_client_id        = aws_cognito_user_pool_client.web.id
      aws_appsync_graphqlEndpoint         = aws_appsync_graphql_api.this.uris["GRAPHQL"]
      aws_appsync_region                  = local.region
      aws_appsync_authenticationType      = "AMAZON_COGNITO_USER_POOLS"
      aws_cognito_username_attributes     = ["EMAIL"]
      aws_cognito_signup_attributes       = ["EMAIL"]
      aws_cognito_mfa_configuration       = "OFF"
      aws_cognito_mfa_types               = ["SMS"]
      aws_cognito_verification_mechanisms = ["EMAIL"]
      aws_cognito_social_providers        = []
      aws_cognito_password_protection_settings = {
        passwordPolicyMinLength  = 8
        passwordPolicyCharacters = []
      }
      oauth = {
        domain          = local.cognito_domain
        scope           = local.oauth_scopes
        redirectSignIn  = local.app_url
        redirectSignOut = local.app_url
        responseType    = "code"
      }
      federationTarget = "COGNITO_USER_POOLS"
    }

    parameters = {
      Login          = var.idc_login_url
      DeploymentType = "terraform"
    }
  }
}

output "user_pool_id" {
  description = "ID of the Cognito user pool."
  value       = aws_cognito_user_pool.this.id
}

output "graphql_api" {
  description = "The AppSync GraphQL API."
  value = {
    id       = aws_appsync_graphql_api.this.id
    arn      = aws_appsync_graphql_api.this.arn
    endpoint = aws_appsync_graphql_api.this.uris["GRAPHQL"]
  }
}

output "machine_auth" {
  description = "Client for the client_credentials flow, when enable_machine_auth is true."
  sensitive   = true
  value = var.enable_machine_auth ? {
    token_url     = "https://${local.cognito_domain}/oauth2/token"
    client_id     = aws_cognito_user_pool_client.machine_auth[0].id
    client_secret = aws_cognito_user_pool_client.machine_auth[0].client_secret
    scope         = "api/admin"
  } : null
}

output "notification_topic_arn" {
  description = "SNS topic TEAM publishes request notifications to."
  value       = aws_sns_topic.notifications.arn
}

output "event_data_store_arn" {
  description = "CloudTrail Lake event data store queried for session activity."
  value       = local.event_data_store_arn
}

output "table_names" {
  description = "DynamoDB table names by model."
  value       = local.table_names
}
