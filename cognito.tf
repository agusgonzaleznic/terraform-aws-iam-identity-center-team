# Sign-in for the web app. Users never get a Cognito password: they arrive from
# IAM Identity Center over SAML, and the pre token generation trigger turns
# their Identity Center group membership into the Admin and Auditors claims.

locals {
  saml_enabled          = var.saml_metadata_url != null
  cognito_domain_prefix = coalesce(var.cognito_domain_prefix, "${var.name}-${substr(sha256(local.account_id), 0, 10)}")
  cognito_domain        = "${aws_cognito_user_pool_domain.this.domain}.auth.${local.region}.amazoncognito.com"
  oauth_scopes          = ["phone", "email", "openid", "profile", "aws.cognito.signin.user.admin"]
}

resource "aws_cognito_user_pool" "this" {
  name = var.name

  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]
  mfa_configuration        = "OFF"
  deletion_protection      = var.deletion_protection ? "ACTIVE" : "INACTIVE"

  username_configuration {
    case_sensitive = false
  }

  # Upstream leaves self sign-up open. Nobody is meant to hold a native account
  # here, so only federated users and administrators can create one.
  admin_create_user_config {
    allow_admin_create_user_only = true
  }

  password_policy {
    minimum_length    = 8
    require_lowercase = false
    require_uppercase = false
    require_numbers   = false
    require_symbols   = false
  }

  schema {
    name                = "email"
    attribute_data_type = "String"
    required            = true
    mutable             = true

    string_attribute_constraints {
      min_length = "0"
      max_length = "2048"
    }
  }

  lambda_config {
    pre_token_generation = aws_lambda_function.pre_token_generation.arn
  }

  tags = local.tags
}

resource "aws_lambda_permission" "cognito_pre_token_generation" {
  statement_id  = "AllowCognitoUserPool"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.pre_token_generation.function_name
  principal     = "cognito-idp.amazonaws.com"
  source_arn    = aws_cognito_user_pool.this.arn
}

resource "aws_cognito_user_pool_domain" "this" {
  domain       = local.cognito_domain_prefix
  user_pool_id = aws_cognito_user_pool.this.id
}

resource "aws_cognito_user_group" "this" {
  for_each = { Auditors = 1, Admin = 2 }

  name         = each.key
  user_pool_id = aws_cognito_user_pool.this.id
  precedence   = each.value
}

resource "aws_cognito_identity_provider" "idc" {
  count = local.saml_enabled ? 1 : 0

  user_pool_id    = aws_cognito_user_pool.this.id
  provider_name   = "IDC"
  provider_type   = "SAML"
  idp_identifiers = ["team"]

  provider_details = {
    MetadataURL = var.saml_metadata_url
  }

  attribute_mapping = {
    email = "Email"
  }

  lifecycle {
    # Cognito fills these in from the metadata document.
    ignore_changes = [provider_details["ActiveEncryptionCertificate"], provider_details["SLORedirectBindingURI"], provider_details["SSORedirectBindingURI"]]
  }
}

resource "aws_cognito_user_pool_client" "web" {
  name         = "${var.name}-web"
  user_pool_id = aws_cognito_user_pool.this.id

  generate_secret               = false
  prevent_user_existence_errors = "ENABLED"
  enable_token_revocation       = true

  # People sign in through the hosted UI and the SAML provider only. The
  # password and custom flows Cognito enables by default stay off.
  explicit_auth_flows = ["ALLOW_REFRESH_TOKEN_AUTH"]

  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = local.oauth_scopes
  callback_urls                        = [local.app_url]
  logout_urls                          = [local.app_url]
  supported_identity_providers         = local.saml_enabled ? [aws_cognito_identity_provider.idc[0].provider_name] : ["COGNITO"]

  read_attributes  = ["email"]
  write_attributes = ["email"]

  access_token_validity  = 60
  id_token_validity      = 60
  refresh_token_validity = 1

  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "days"
  }
}

# Machine-to-machine access to the admin operations of the API (optional).

resource "aws_cognito_resource_server" "api" {
  count = var.enable_machine_auth ? 1 : 0

  identifier   = "api"
  name         = "api"
  user_pool_id = aws_cognito_user_pool.this.id

  scope {
    scope_name        = "admin"
    scope_description = "Provides Admin access to machine authentication flows"
  }
}

resource "aws_cognito_user_pool_client" "machine_auth" {
  count = var.enable_machine_auth ? 1 : 0

  name         = "${var.name}-machine-auth"
  user_pool_id = aws_cognito_user_pool.this.id

  generate_secret                      = true
  explicit_auth_flows                  = ["ALLOW_REFRESH_TOKEN_AUTH"]
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = ["https://localhost"]
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["client_credentials"]
  allowed_oauth_scopes                 = ["${aws_cognito_resource_server.api[0].identifier}/admin"]
}

# Identity pool. The app authorizes with user pool tokens, but the Amplify
# client library still exchanges them for credentials after sign-in. The roles
# carry no permissions; the API's resolvers refer to them by name.

resource "aws_cognito_identity_pool" "this" {
  identity_pool_name               = var.name
  allow_unauthenticated_identities = false

  cognito_identity_providers {
    client_id               = aws_cognito_user_pool_client.web.id
    provider_name           = aws_cognito_user_pool.this.endpoint
    server_side_token_check = false
  }

  tags = local.tags
}

locals {
  identity_pool_roles = { auth = "authenticated", unauth = "unauthenticated" }
}

data "aws_iam_policy_document" "identity_pool_assume" {
  for_each = local.identity_pool_roles

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = ["cognito-identity.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "cognito-identity.amazonaws.com:aud"
      values   = [aws_cognito_identity_pool.this.id]
    }

    condition {
      test     = "ForAnyValue:StringLike"
      variable = "cognito-identity.amazonaws.com:amr"
      values   = [each.value]
    }
  }
}

resource "aws_iam_role" "identity_pool" {
  for_each = local.identity_pool_roles

  name               = "${var.name}-identity-pool-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.identity_pool_assume[each.key].json
  tags               = local.tags
}

resource "aws_cognito_identity_pool_roles_attachment" "this" {
  identity_pool_id = aws_cognito_identity_pool.this.id

  roles = {
    authenticated   = aws_iam_role.identity_pool["auth"].arn
    unauthenticated = aws_iam_role.identity_pool["unauth"].arn
  }
}
