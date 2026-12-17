# terraform-aws-iam-identity-center-team

Terraform module that deploys [TEAM](https://aws-samples.github.io/iam-identity-center-team/)
(Temporary Elevated Access Management for AWS IAM Identity Center) as plain
Terraform resources.

Upstream ships TEAM as an Amplify Gen 1 project: a CloudFormation stack creates
an Amplify app with an `AdministratorAccess` service role, and the Amplify
build generates and deploys the backend from a CodeCommit repository. This
module creates that backend directly, so there is no Amplify CLI, no build
role with administrator rights and no CloudFormation stack to reason about.

> **Status: not yet applied to an AWS account.** The module passes
> `terraform validate` and its mocked tests, and the frontend builds against
> its outputs. Nothing has been deployed with it so far. Treat the first apply
> as a test and do it in a non-production organization or account first.

## What it creates

| Area | Resources |
| --- | --- |
| Sign-in | Cognito user pool, hosted UI domain, web client, SAML provider for IAM Identity Center, identity pool, `Admin` and `Auditors` groups, pre token generation trigger |
| API | AppSync GraphQL API with 66 pipeline resolvers and 100 functions, generated from the upstream schema |
| Data | 6 DynamoDB tables (requests, sessions, Approvers, Eligibility, Settings, OUAccountsCache) |
| Logic | 21 Lambda functions, 5 Step Functions state machines, SNS topic |
| Audit | CloudTrail Lake event data store (or an existing one) |
| Web app | Amplify Hosting app and branch, with upstream's rewrites and security headers |

Lambda code, state machine definitions and the GraphQL schema are upstream's,
unmodified. `UPSTREAM` records the commit they were taken from (v1.5.2).

## Requirements

Terraform `>= 1.17` and the AWS provider `>= 6.75`. Built and tested with Terraform 1.17.3 (pinned in `mise.toml`) and AWS provider 6.75.0.

## Usage

```hcl
module "team" {
  source = "git::ssh://git@github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team.git?ref=<commit>"

  idc_login_url      = "https://d-1234567890.awsapps.com/start"
  team_admin_group   = "team-admins"
  team_auditor_group = "team-auditors"

  saml_metadata_url = null # set in step 3
}

output "team_saml_application" { value = module.team.saml_application }
output "team_frontend" { value = module.team.frontend }
```

Deploy it in the account that is delegated administrator for IAM Identity
Center (upstream advises against the management account), in the Region of
the Identity Center instance.

1. **Management account, once.** Enable trusted access for `account`,
   `cloudtrail` and `sso`, then register the TEAM account as delegated
   administrator: `modules/delegated-admin`.
2. **First apply** with `saml_metadata_url = null`.
3. **Identity Center application.** In the Identity Center console add a
   custom SAML 2.0 application using the `saml_application` output (start URL,
   ACS URL, audience), map `Subject` to `${user:subject}` (persistent) and add
   the attribute `Email` = `${user:email}` (basic). Assign the users or groups
   that may use TEAM. Copy the application's SAML metadata URL into
   `saml_metadata_url` and apply again. Identity Center has no API for custom
   SAML applications, so this step cannot be Terraform.
4. **Publish the web app.**

   ```sh
   git clone --branch v1.5.2 https://github.com/aws-samples/iam-identity-center-team upstream
   terraform output -json team_frontend > frontend.json
   tools/deploy-frontend.sh upstream frontend.json
   ```

   Repeat this step when an apply changes the `frontend` output.

## Differences from upstream

Deliberate:

- No Amplify build role with `AdministratorAccess`, no CodeCommit repository,
  no deployment bucket.
- Cognito self sign-up is off. Upstream leaves it on; only federated users are
  meant to exist.
- Lambda IAM statements name the exact DynamoDB tables instead of
  `table/Settings-*` style wildcards.
- The pre token generation function gets no API permission and no API
  environment variables. Its code uses neither, and they would make the user
  pool and the API depend on each other.
- Lambda and AppSync log groups are managed, with a retention period.
- DynamoDB tables and the user pool have deletion protection by default.
- `Query.updateRequestData` has no resolver. Upstream wires it to a
  `teamupdateRequest` function that does not exist in its repository.
- Resource names: `<name>-...` instead of Amplify's generated names.

Not yet covered:

- Custom domain association for the web app (`custom_domain` only sets the
  sign-in redirect URLs).
- Migration of data from an existing upstream deployment.

One point to know about: the resolvers are generated with
`@aws-amplify/graphql-transformer` 2.5.3, the current release. Upstream builds
with whatever version Amplify CLI 14.0.0 resolves at build time, so the two
can differ in generated resolver code. The feature flags are upstream's.

## Updating to a new upstream release

```sh
git -C upstream fetch --tags && git -C upstream checkout <tag>
tools/sync-upstream.sh upstream     # sources, state machines, API artifacts, UPSTREAM
tools/build-lambdas.py              # add --lock to refresh dependency pins
terraform init -backend=false && terraform test
```

Then compare upstream's `amplify/backend/function/*/*-cloudformation-template.json`
with `lambda.tf` for new functions, environment variables or permissions, and
`amplify/backend/custom` with the matching `.tf` files. That part is manual.

`lambda/dist/*.zip` are committed so that an apply needs neither pip nor npm.
They are reproducible: rebuilding without source or pin changes leaves git clean.

## Tests

```sh
terraform init -backend=false
terraform test
```

The tests apply the module against a mocked AWS provider. They need no
credentials and create nothing.
