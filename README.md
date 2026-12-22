<div align="center">

<img src="https://raw.githubusercontent.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/main/assets/emblem.svg?sanitize=true" width="88" alt="A clock with a third of its rim marked, the emblem of the TEAM module: access that ends on time">

# ⏳ terraform-aws-iam-identity-center-team

### Temporary elevated access for IAM Identity Center, as plain Terraform.

**A Terraform and OpenTofu module that deploys [TEAM](https://aws-samples.github.io/iam-identity-center-team/),
AWS's open-source approval workflow for time-bound access to AWS accounts.** Upstream ships it as an
Amplify project that builds itself inside your account with an administrator role. This module
creates the same backend as ordinary resources you can read, plan and review.

<br>

[![registry](https://img.shields.io/badge/registry-agusgonzaleznic%2Fiam--identity--center--team%2Faws-555D6D?style=for-the-badge&labelColor=1A1D23&logo=terraform&logoColor=FAFAFA)](https://registry.terraform.io/modules/agusgonzaleznic/iam-identity-center-team/aws)
[![release](https://img.shields.io/github/v/release/agusgonzaleznic/terraform-aws-iam-identity-center-team?style=for-the-badge&labelColor=1A1D23&color=555D6D&logo=github&logoColor=FAFAFA)](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/releases)
<br>
![terraform](https://img.shields.io/badge/Terraform-%3E%3D_1.8-555D6D?style=for-the-badge&labelColor=1A1D23&logo=terraform&logoColor=FAFAFA)
![opentofu](https://img.shields.io/badge/OpenTofu-%3E%3D_1.8-555D6D?style=for-the-badge&labelColor=1A1D23&logo=opentofu&logoColor=FAFAFA)
![aws provider](https://img.shields.io/badge/AWS_provider-%3E%3D_6.75-555D6D?style=for-the-badge&labelColor=1A1D23)
![upstream](https://img.shields.io/badge/TEAM-v1.5.2-555D6D?style=for-the-badge&labelColor=1A1D23)
<br>
![ci](https://img.shields.io/badge/CI-fmt_%C2%B7_validate_%C2%B7_mocked_tests_%C2%B7_LocalStack-555D6D?style=for-the-badge&labelColor=1A1D23)
![licence](https://img.shields.io/badge/licence-Apache--2.0-555D6D?style=for-the-badge&labelColor=1A1D23)

<br>

**[Status](#-status) · [Quick start](#-quick-start) · [What it builds](#-what-it-builds) · [Cost](#-what-it-costs) · [Deploying](#-from-zero-to-sign-in) · [Security](#-security-model) · [Defaults](#-where-it-differs-from-upstream) · [Limits](#-what-it-doesnt-do) · [Reference](#-reference) · [Upstream](#-following-upstream) · [CI](#-what-ci-checks) · [Contributing](#-contributing) · [Releases](#-how-a-release-happens) · [Docs](#-documentation) · [Support](#-support-this-project) · [Licence](#-licence)**

</div>

---

## 🚦 Status

**As of 18 December 2026 I have not applied this module to an AWS account, and its 0.x releases
are for testing it.** CI applies it to [LocalStack](https://www.localstack.cloud/), an emulator, where
all of it creates except the CloudTrail Lake event data store, which LocalStack doesn't offer. It
passes `validate` and its tests against a mocked AWS provider, with Terraform and with OpenTofu.

That shows the module is wired correctly and that an emulator accepts every request it makes. It
doesn't show that TEAM works once deployed: nobody has signed in, sent a request or been granted
access through it. Treat your first apply as a test, in an organization or account you can afford
to break, and tell me what you find. Read the [security model](#-security-model) before you do.

## 🧭 What this is

[TEAM](https://github.com/aws-samples/iam-identity-center-team) (Temporary Elevated Access
Management) lets a person ask for a permission set on an account for a few hours, routes the request
to an approver, grants the access when the time comes and removes it when the time is up. Every
session is recorded and can be audited.

Upstream deploys it with shell scripts and one CloudFormation stack. That stack creates an Amplify
app with the `AdministratorAccess` policy, and the Amplify build then generates and deploys the
backend from a CodeCommit repository. Most of what ends up in your account is in no file you can
read beforehand.

This module creates that backend directly: the sign-in, the GraphQL API with every resolver, the
tables, the functions, the state machines and the hosting. The Lambda code, the state machine
definitions and the GraphQL schema are upstream's, unmodified, taken from release v1.5.2. The file
[`UPSTREAM`](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/UPSTREAM)
records the exact commit.

It works with both [Terraform](https://www.terraform.io/) and [OpenTofu](https://opentofu.org/),
from version 1.8 of either. On 17 December 2026 I ran the checks on the oldest and the newest
release of each: Terraform 1.8.5 and 1.17.3, OpenTofu 1.8.9 and 1.13.11.

## ⚡ Quick start

```hcl
module "team" {
  source  = "agusgonzaleznic/iam-identity-center-team/aws"
  version = "~> 0.1"

  idc_login_url      = "https://d-1234567890.awsapps.com/start"
  team_admin_group   = "team-admins"
  team_auditor_group = "team-auditors"
}

output "team_saml_application" {
  value = module.team.saml_application
}

output "team_frontend" {
  value = module.team.frontend
}
```

Three inputs are required: the URL of your IAM Identity Center access portal, and the display names
of the two Identity Center groups whose members administer and audit TEAM. Everything else has a
default, listed in the [reference](#-reference). With the defaults it also creates a CloudTrail Lake
event data store for the whole organization, whose cost grows with the organization's activity:
[what it costs](#-what-it-costs) has the figures and the inputs that change it.

Until the first release, and with OpenTofu if its registry doesn't list the module, use the Git
source with a commit or a release tag and drop the `version` line:

```hcl
  source = "git::https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team.git?ref=<commit>"
```

Apply it in the account that is delegated administrator for IAM Identity Center, in the Region of
your Identity Center instance. One apply isn't enough to sign in:
[from zero to sign-in](#-from-zero-to-sign-in) has the four steps.

## 📦 What it builds

```mermaid
flowchart TD
  U["A person in<br/>IAM Identity Center"] -->|"SAML"| COG["Cognito user pool<br/>hosted UI · web client"]
  COG --> PTG["Pre token generation function<br/>Identity Center groups become<br/>Admin and Auditors claims"]
  COG --> WEB["Amplify Hosting<br/>the React app"]
  WEB -->|"GraphQL"| API["AppSync API<br/>66 resolvers · 100 pipeline functions"]
  API --> DDB["6 DynamoDB tables<br/>requests · sessions · Approvers<br/>Eligibility · Settings · OUAccountsCache"]
  API --> FN["13 functions behind the API<br/>accounts · OUs · permission sets<br/>users · groups · logs"]
  DDB -->|"stream of requests"| RT["Router function"]
  RT --> D1{"Approval needed?"}
  D1 -->|"yes"| APP["Approval state machine"]
  D1 -->|"no"| SCH["Schedule state machine"]
  APP -->|"approved"| SCH
  APP -->|"rejected or cancelled"| REJ["Reject state machine"]
  SCH --> GR["Grant state machine<br/>creates the account assignment"]
  GR -->|"when the time is up"| RV["Revoke state machine<br/>deletes the account assignment"]
  GR --> NT["Notifications function<br/>SNS · SES · Slack"]
  RV --> NT
  DDB -->|"stream of sessions"| LG["Log collector function"]
  LG --> CT["CloudTrail Lake<br/>event data store"]
  RV --> OUT["Access granted for the approved window,<br/>removed at its end, with a record of the session"]
  CT --> OUT

  classDef default fill:#FFFFFF,stroke:#89909F,color:#1A1D23
  classDef decide fill:#E9EAED,stroke:#555D6D,color:#1A1D23
  classDef outcome fill:#FFFFFF,stroke:#DE3412,stroke-width:2px,color:#1A1D23
  class D1 decide
  class OUT outcome
```

| Area | File | What the module creates |
|---|---|---|
| Sign-in | `cognito.tf` | A user pool with a hosted UI domain, a web client, the `Admin` and `Auditors` groups, an identity pool with two empty roles, and a SAML provider once `saml_metadata_url` is set |
| API | `appsync.tf` | One AppSync GraphQL API with 20 data sources, 100 pipeline functions and 66 resolvers, its log group and two IAM roles |
| Encryption | `kms.tf` | One customer managed KMS key, with rotation, for the tables, the topic, the queue, the function settings and every log group |
| Data | `dynamodb.tf` | 6 tables, on demand, with streams, point-in-time recovery and deletion protection |
| Functions | `lambda.tf` | 21 Lambda functions on arm64 (18 Python 3.13, 3 Node.js 24), each with its own role and log group, tracing and a shared dead-letter queue, and two stream triggers |
| Workflows | `stepfunctions.tf` | 5 state machines with a role each, and their log group |
| Notifications | `sns.tf` | One SNS topic |
| Audit | `cloudtrail.tf` | One CloudTrail Lake event data store for management events, unless you pass an existing one |
| Web app | `hosting.tf` | An Amplify Hosting app and its `main` branch, with upstream's rewrites and security headers |
| Management account | `modules/delegated-admin` | A separate small module: the three delegated administrator registrations TEAM needs |

The API is the part upstream never writes down. Its schema uses Amplify directives such as `@model`
and `@auth`, which the Amplify CLI expands into resolvers while it deploys. I run that same expansion
offline, with upstream's feature flags and `@aws-amplify/graphql-transformer` 2.5.3, the release
Amplify Gen 2 runs (the CLI still pins 1.8.7, which cannot move to an `aws-cdk-lib` without open
advisories). The result is in `appsync/`: the compiled schema, 336 mapping templates and a manifest
that `appsync.tf` loops over. The compile stops unless every operation upstream's web app sends
validates against that schema. One line of the generated templates is changed on purpose, described
[below](#-where-it-differs-from-upstream).

## 💶 What it costs

One charge is fixed: the KMS customer managed key, at USD 1 a month (USD 2 after its first yearly
rotation, USD 3 after the second, then flat). The rest is billed per use. The one item that doesn't
follow TEAM's own use is the CloudTrail Lake event data store the module creates by default: it
ingests the management events of the whole organization, in every Region, at USD 0.75 per GB, so its
cost follows your organization's activity. `cloudtrail_audit_logs` narrows it to read or write events
or stops ingestion with `none`, and `cloudtrail_event_data_store_arn` uses an existing store instead.
AWS closed CloudTrail Lake to new customers on 31 May 2026
([notice](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/cloudtrail-lake-service-availability-change.html));
if your organization doesn't use it yet, read the notice before relying on the default store. The
same notice says Lake now gets only critical bug fixes and security updates, won't ingest events
from new accounts added to an organization, and recommends migrating to CloudWatch. TEAM queries
this store for session activity, so that view depends on Lake.

Deletion protection is on by default for the tables, the user pool and the event data store, so
`destroy` stops on them, and the store keeps ingesting, until you set `deletion_protection` and
`cloudtrail_termination_protection` to `false`.

The example is a small organisation: 50 people signing in through IAM Identity Center, 100 access
requests a month (each approved, granted and revoked), default retention, notifications off, in an
account past its 12-month AWS Free Tier. Its usage figures are estimates, not measurements.

| Item | Pricing | Fixed a month | Example month |
|---|---|---|---|
| KMS key | USD 1 per key-month; USD 1 more for each of the first two rotations | USD 1.00 | USD 1.00 |
| CloudTrail Lake ingestion | USD 0.75 per GB of management events | USD 0.75 per GB | USD 0.75 per GB |
| CloudTrail Lake queries | USD 0.005 per GB scanned | USD 0 | up to USD 0.12 per GB ingested |
| Cognito | 50 federated monthly active users free, then USD 0.015 each | USD 0 | USD 0 |
| AppSync | USD 4 per million operations; USD 2 per million real-time updates; USD 0.08 per million connection-minutes | USD 0 | USD 0.15 |
| Amplify Hosting | USD 0.023 per GB-month stored; USD 0.15 per GB served | under USD 0.01 | USD 0.30 |
| DynamoDB | USD 0.625 per million writes; USD 0.125 per million reads | about USD 0 | USD 0.01 |
| Step Functions | 4,000 state transitions a month free, then USD 0.000025 each | USD 0 | USD 0 |
| Lambda, X-Ray, CloudWatch Logs, SQS, KMS requests | inside their monthly free allowances | USD 0 | USD 0 |
| **Total** | | **USD 1.00 + Lake ingestion** | **about USD 1.46 + Lake** |

The 50 free federated users are shared by every user pool in the account or organization. On an
account still in its 12-month Free Tier, AppSync and Amplify cost nothing at this size; accounts
opened since 15 July 2025 get Free Tier credits instead. The Lambda, X-Ray, CloudWatch Logs, SQS and
KMS request lines assume the account has those monthly allowances to spare and that they continue
after the 12-month Free Tier, which is not verified. Prices are
AWS list prices read on 18 December 2026; where a page names a Region it is US East (N. Virginia).
They differ by Region and change over time:
[KMS](https://aws.amazon.com/kms/pricing/),
[CloudTrail](https://aws.amazon.com/cloudtrail/pricing/),
[Cognito](https://aws.amazon.com/cognito/pricing/),
[AppSync](https://aws.amazon.com/appsync/pricing/),
[Amplify Hosting](https://aws.amazon.com/amplify/amplifyhosting/),
[DynamoDB](https://aws.amazon.com/dynamodb/pricing/on-demand/),
[Step Functions](https://aws.amazon.com/step-functions/pricing/),
[Lambda](https://aws.amazon.com/lambda/pricing/),
[CloudWatch](https://aws.amazon.com/cloudwatch/pricing/).

## 🚀 From zero to sign-in

```mermaid
flowchart TD
  A["1 · Management account<br/>trusted access and<br/>modules/delegated-admin"] --> B["2 · TEAM account<br/>first apply, saml_metadata_url = null"]
  B --> C["3 · Identity Center console<br/>custom SAML application from<br/>the saml_application output"]
  C --> D["Second apply<br/>with saml_metadata_url set"]
  D --> E["4 · tools/deploy-frontend.sh<br/>builds and publishes the web app"]
  E --> F["People sign in at app_url"]

  classDef default fill:#FFFFFF,stroke:#89909F,color:#1A1D23
  classDef outcome fill:#FFFFFF,stroke:#DE3412,stroke-width:2px,color:#1A1D23
  class F outcome
```

**1. Management account, once.** Enable trusted access for `account.amazonaws.com`,
`cloudtrail.amazonaws.com` and `sso.amazonaws.com` wherever you manage your organization, then
register the TEAM account as delegated administrator for the three:

```hcl
module "team_delegated_admin" {
  source  = "agusgonzaleznic/iam-identity-center-team/aws//modules/delegated-admin"
  version = "~> 0.1"

  team_account_id = "111122223333"
}
```

**2. First apply.** Apply the module from the [quick start](#-quick-start) in the TEAM account. Leave
`saml_metadata_url` at `null`.

**3. The Identity Center application.** Identity Center has no API for custom SAML applications, so
this step is by hand. In the Identity Center console add a custom SAML 2.0 application with the
three values of the `saml_application` output:

| Console field | Output |
|---|---|
| Application start URL | `saml_application.start_url` |
| Application ACS URL | `saml_application.acs_url` |
| Application SAML audience | `saml_application.audience` |

Map `Subject` to `${user:subject}` with the format `persistent`, add the attribute `Email` with the
value `${user:email}` and the format `basic`, and assign the people or groups who may use TEAM. Copy
the application's SAML metadata URL into `saml_metadata_url` and apply again.

**4. Publish the web app.** The React app is built against the values of your deployment, so it's
uploaded after the apply. Clone this repository and upstream at the commit in `UPSTREAM`:

```sh
git clone https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team.git
git clone --branch v1.5.2 https://github.com/aws-samples/iam-identity-center-team.git upstream

terraform output -json team_frontend > frontend.json
terraform-aws-iam-identity-center-team/tools/deploy-frontend.sh upstream frontend.json
```

The script needs Node.js, npm, jq, zip, curl and the AWS CLI with credentials for the TEAM account.
It refuses an upstream checkout at any other commit. Run it again whenever an apply changes the
`frontend` output.

## 🔐 Security model

TEAM hands out access to your AWS accounts, so the account it runs in is as sensitive as the
organization itself. A security review of this module on 17 December 2026 found the points
below. The ones the module could fix are fixed, and listed in the
[next section](#-where-it-differs-from-upstream), except one left open until it can be tested in
a real account: a signed-in user may be able to change their own e-mail attribute in Cognito
(finding 19 in the
[security review](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/docs/security.md#19-users-may-be-able-to-change-their-own-e-mail-attribute)).
These are the ones you have to know about,
because they come from how TEAM works or from upstream's code, which the module doesn't patch.

**Who is as powerful as an organization administrator.** In the TEAM account, anyone who can do one
of these can give themselves any permission set on any account:

| They can | Because |
|---|---|
| Write to the `requests`, `Eligibility` or `Approvers` tables | The router acts on what the tables say |
| Start, change or replace a state machine, or pass its role | The grant state machine creates account assignments |
| Change a function's code or pass its role | The router starts the state machines, and others decide eligibility |
| Change the user pool, its SAML provider or the pre token generation function | They decide who is a TEAM administrator |
| Deploy to the Amplify app | The web app holds every signed-in user's token |
| Read the Lambda log groups | See the note on tokens below |

Keep that account small, and treat write access to it as access to everything.

**What every signed-in user can see.** Upstream's API lets any signed-in user subscribe to every
request as it's created and updated, with its requester, account, role, justification and approvers.
Any signed-in user can also list all Identity Center users and groups, all accounts and all
eligibility policies. Owner checks apply to queries, not to these.

**Approvers must not be able to request what they approve.** The only guard against approving your
own request compares e-mail addresses in the router function. A person who is both a requester and
a member of the approver group for the same account can turn a colleague's rejection of their
request into an approval, and the record then names the colleague. Build approver groups so that
nobody approves for an account they can request.

**`enable_machine_auth` widens the circle.** The client secret it creates makes its holder a TEAM
administrator. Anyone who may call `cognito-idp:DescribeUserPoolClient` on the pool can read that
secret, and so can anyone who can read your Terraform state. Leave it off unless you need it, and
if you turn it on, deny that action to everyone but the automation.

**Tokens and logs.** Four of upstream's functions print the event they receive, two of them behind
the API. The generated API used to pass the caller's token to every function behind it inside that
event; this module removes it. The
functions still log who called and with which arguments, for 365 days by default.

**Session log queries.** Any signed-in user can create a session record and read the CloudTrail Lake
query built from it. Upstream builds that query by joining strings. The module limits the functions
to the one event data store TEAM uses, so the reach is that store and the cost of the queries.

**Destroying the module during a session leaves the access in place.** Removal is a step of the
running grant execution. Stop that execution, or destroy the state machines, and the account
assignment stays until somebody deletes it.

**What you ship is what's in the repository.** The Lambda zips are committed. CI rebuilds them, and
every resolver template, from upstream's own commit and from hash-pinned dependencies, and fails on
any difference. I haven't read the third-party packages inside the zips.

## 🔒 Where it differs from upstream

On purpose:

| Topic | Upstream | This module |
|---|---|---|
| Deployment role | An Amplify service role with `AdministratorAccess` builds the backend | No such role. Terraform creates the resources with whatever identity you run it as |
| Source repository | CodeCommit, or an external repository with a token in Secrets Manager | None |
| Self sign-up in Cognito | Open | Off. Only people arriving from Identity Center, or created by an administrator, get an account |
| Sign-in flows of the web client | Password and custom flows allowed, as Cognito's default | Refresh only. People sign in through the hosted UI and the SAML provider |
| What the API passes to a function | The whole HTTP request, with the caller's token in its headers | Not the request. This is the one line changed in the generated templates; no function reads it |
| GraphQL transformer that generates the resolvers | 1.8.7, the release the Amplify CLI pins | 2.5.3, compiled offline. [`design-review.md`](docs/design-review.md#compile-the-schema-offline) lists what that changes in the generated API |
| Asking the API for its schema | Allowed | Introspection is off |
| Lambda permissions on tables | Wildcards such as `table/Settings-*` | The ARN of each table the function uses |
| Roles of the state machines and of the API's data sources | Any state machine or API in the account can be given them | Each role can only be assumed for its own state machine, or for this API |
| IAM actions of the grant and revoke state machines | Create, change and delete any role in the account | Only the roles Identity Center manages (`aws-reserved/sso.amazonaws.com`) |
| CloudTrail Lake queries | On every event data store | On the one TEAM uses |
| Stream records a function can't process | Dropped after three tries | Kept in the dead-letter queue |
| Event data store | Unencrypted with a key of yours, no termination protection | The module's key, termination protection on (`cloudtrail_termination_protection`) |
| Pre token generation function | May call the API and gets its ID and URL | Gets neither. Its code uses neither, and the user pool and the API would otherwise depend on each other |
| Encryption at rest | AWS owned and AWS managed keys; the function log groups aren't encrypted with a key | One customer managed key for everything. Its policy lets any principal of the account use it through DynamoDB, SNS, SQS and Lambda, and lets CloudWatch Logs and CloudTrail use it. It also gives the account `kms:*`, so a principal whose IAM policy allows KMS actions on the key can use it directly |
| Log groups | Created by the services, kept for ever. The state machines' group keeps 14 days | Created here, kept for `log_retention_in_days` (365 by default) |
| Lambda functions | No tracing, no dead-letter queue | X-Ray tracing on, and one encrypted SQS queue for asynchronous invocations that fail every retry |
| Node.js runtime of `teamStatus`, `teamgetLogs` and `teamqueryLogs` | Node.js 22, which AWS deprecates on 30 May 2027 | Node.js 24, supported until 30 April 2028. Their code is unchanged; all three handlers are `async`, which Node.js 24 requires |
| Deletion protection | Off | On for the tables and the user pool (`deletion_protection`) |
| `Query.updateRequestData` | Wired to a function `teamupdateRequest` that isn't in upstream's repository | No resolver |
| Resource names | Generated by Amplify | `<name>-...`, with `name` defaulting to `team` |

Kept as upstream has it, and worth knowing before you apply:

- **The event data store keeps events for 7 days** (`cloudtrail_retention_days`). With
  `cloudtrail_organization_enabled` it takes in the management events of every account, which is
  what you pay for.
- **`ses:SendEmail` is allowed on every identity** for the notifications function and four of the
  state machines.
- **The functions read Identity Center, Organizations and the identity store with wildcard
  resources**, as upstream grants them. Those are read actions.

Two of my changes could turn out too tight, and only a real account will tell. If the grant state
machine fails with an IAM error when it assigns access into the TEAM account itself, the role path
above is the place to look. If a table, the topic or a log group can't use the key, look at the key
policy in `kms.tf`.

## 🧱 What it doesn't do

- **It hasn't run in a real account.** See [status](#-status).
- **No fix for upstream's weaknesses.** The [security model](#-security-model) lists them.
- **No Identity Center application.** Step 3 above is by hand, because the API doesn't offer it.
- **No frontend in the plan.** Terraform creates the hosting. A script uploads the app.
- **No custom domain association.** `custom_domain` sets the sign-in redirect URLs to your host
  name. You attach the domain to the Amplify app yourself.
- **No trusted access.** `modules/delegated-admin` registers the delegated administrators. It
  doesn't enable the three services in your organization.
- **No migration.** There's no path from an existing upstream deployment to this module: the tables
  and the user pool have different names.
- **No upstream patches.** The Lambda code and the state machines are upstream's as they are,
  including their bugs.
- **One copy per `name`.** Two copies in the same account and Region need two different values.

## 📘 Reference

The block between the markers below is generated by the `terraform_docs` pre-commit hook from the
module's `.tf` files. I don't edit it by hand.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.8 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.75 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [aws_amplify_app.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/amplify_app) | resource |
| [aws_amplify_branch.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/amplify_branch) | resource |
| [aws_appsync_datasource.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/appsync_datasource) | resource |
| [aws_appsync_function.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/appsync_function) | resource |
| [aws_appsync_graphql_api.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/appsync_graphql_api) | resource |
| [aws_appsync_resolver.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/appsync_resolver) | resource |
| [aws_cloudtrail_event_data_store.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudtrail_event_data_store) | resource |
| [aws_cloudwatch_log_group.appsync](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_log_group.lambda](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_log_group.sfn](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cognito_identity_pool.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cognito_identity_pool) | resource |
| [aws_cognito_identity_pool_roles_attachment.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cognito_identity_pool_roles_attachment) | resource |
| [aws_cognito_identity_provider.idc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cognito_identity_provider) | resource |
| [aws_cognito_resource_server.api](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cognito_resource_server) | resource |
| [aws_cognito_user_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cognito_user_group) | resource |
| [aws_cognito_user_pool.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cognito_user_pool) | resource |
| [aws_cognito_user_pool_client.machine_auth](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cognito_user_pool_client) | resource |
| [aws_cognito_user_pool_client.web](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cognito_user_pool_client) | resource |
| [aws_cognito_user_pool_domain.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cognito_user_pool_domain) | resource |
| [aws_dynamodb_table.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dynamodb_table) | resource |
| [aws_iam_role.appsync_data_sources](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.appsync_logs](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.identity_pool](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.lambda](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.sfn](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.appsync_data_sources](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.appsync_logs](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.lambda](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.pre_token_generation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.sfn](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_kms_alias.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_alias) | resource |
| [aws_kms_key.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_key) | resource |
| [aws_lambda_event_source_mapping.get_logs_sessions](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_event_source_mapping) | resource |
| [aws_lambda_event_source_mapping.router_requests](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_event_source_mapping) | resource |
| [aws_lambda_function.pre_token_generation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_function) | resource |
| [aws_lambda_function.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_function) | resource |
| [aws_lambda_permission.cognito_pre_token_generation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_permission) | resource |
| [aws_sfn_state_machine.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sfn_state_machine) | resource |
| [aws_sns_topic.notifications](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sns_topic) | resource |
| [aws_sqs_queue.lambda_dead_letters](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sqs_queue) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_iam_policy_document.appsync_data_sources](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.appsync_data_sources_assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.appsync_logs](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.appsync_logs_assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.identity_pool_assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.kms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.lambda](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.lambda_assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.pre_token_generation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.sfn](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.sfn_assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_cloudtrail_audit_logs"></a> [cloudtrail\_audit\_logs](#input\_cloudtrail\_audit\_logs) | Management events the TEAM CloudTrail Lake event data store ingests: read\_write, read, write or none. Ignored when cloudtrail\_event\_data\_store\_arn is set. | `string` | `"read_write"` | no |
| <a name="input_cloudtrail_event_data_store_arn"></a> [cloudtrail\_event\_data\_store\_arn](#input\_cloudtrail\_event\_data\_store\_arn) | ARN of an existing CloudTrail Lake event data store to query for session activity. Null creates one. If the store is encrypted with a customer managed key, that key must let the roles of teamgetLogs and teamqueryLogs use kms:Decrypt and kms:GenerateDataKey: the module grants this only for the store it creates. | `string` | `null` | no |
| <a name="input_cloudtrail_organization_enabled"></a> [cloudtrail\_organization\_enabled](#input\_cloudtrail\_organization\_enabled) | Collect events from every account in the organization. Needs the account to be the management account or a CloudTrail delegated administrator. | `bool` | `true` | no |
| <a name="input_cloudtrail_retention_days"></a> [cloudtrail\_retention\_days](#input\_cloudtrail\_retention\_days) | Retention of the event data store this module creates. Upstream uses 7. | `number` | `7` | no |
| <a name="input_cloudtrail_termination_protection"></a> [cloudtrail\_termination\_protection](#input\_cloudtrail\_termination\_protection) | Protect the event data store this module creates from deletion. It holds the record of what people did with elevated access. Upstream leaves it off. | `bool` | `true` | no |
| <a name="input_cognito_domain_prefix"></a> [cognito\_domain\_prefix](#input\_cognito\_domain\_prefix) | Prefix of the Cognito hosted UI domain. Must be unique in the Region. Null uses the value of name, a hyphen and ten characters derived from the account ID. | `string` | `null` | no |
| <a name="input_custom_domain"></a> [custom\_domain](#input\_custom\_domain) | Host name the app is served on, for example team.example.com. Used for the sign-in redirect URLs. Null uses the Amplify default domain. The domain association itself is not managed here. | `string` | `null` | no |
| <a name="input_deletion_protection"></a> [deletion\_protection](#input\_deletion\_protection) | Protect the DynamoDB tables and the Cognito user pool from deletion. | `bool` | `true` | no |
| <a name="input_enable_machine_auth"></a> [enable\_machine\_auth](#input\_enable\_machine\_auth) | Create the Cognito resource server and client\_credentials app client that upstream's api-machine-auth.sh creates, for managing TEAM policies from automation. Its secret makes the holder a TEAM administrator, and anyone who may call cognito-idp:DescribeUserPoolClient on the pool, or read the Terraform state, can read the secret. | `bool` | `false` | no |
| <a name="input_idc_login_url"></a> [idc\_login\_url](#input\_idc\_login\_url) | IAM Identity Center access portal URL, for example https://d-1234567890.awsapps.com/start. Shown in the app and used in notifications. | `string` | n/a | yes |
| <a name="input_log_retention_in_days"></a> [log\_retention\_in\_days](#input\_log\_retention\_in\_days) | Retention of the Lambda, AppSync and Step Functions log groups. | `number` | `365` | no |
| <a name="input_name"></a> [name](#input\_name) | Prefix for every resource name. Change it to run more than one copy in an account and Region. | `string` | `"team"` | no |
| <a name="input_ou_cache_ttl"></a> [ou\_cache\_ttl](#input\_ou\_cache\_ttl) | Seconds the list of accounts in an OU is cached. | `number` | `604800` | no |
| <a name="input_point_in_time_recovery"></a> [point\_in\_time\_recovery](#input\_point\_in\_time\_recovery) | Enable point-in-time recovery on the DynamoDB tables. | `bool` | `true` | no |
| <a name="input_saml_metadata_url"></a> [saml\_metadata\_url](#input\_saml\_metadata\_url) | SAML metadata URL of the IAM Identity Center application created for TEAM. Leave null for the first apply, create the application from the saml\_application outputs, then set it. | `string` | `null` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags added to every resource that supports them. | `map(string)` | `{}` | no |
| <a name="input_team_admin_group"></a> [team\_admin\_group](#input\_team\_admin\_group) | Display name of the IAM Identity Center group whose members administer TEAM. | `string` | n/a | yes |
| <a name="input_team_auditor_group"></a> [team\_auditor\_group](#input\_team\_auditor\_group) | Display name of the IAM Identity Center group whose members audit TEAM. | `string` | n/a | yes |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_app_url"></a> [app\_url](#output\_app\_url) | URL of the TEAM web app. |
| <a name="output_event_data_store_arn"></a> [event\_data\_store\_arn](#output\_event\_data\_store\_arn) | CloudTrail Lake event data store queried for session activity. |
| <a name="output_frontend"></a> [frontend](#output\_frontend) | What tools/deploy-frontend.sh needs to build and publish the web app: the Amplify app and branch, src/aws-exports.js and src/parameters.json. |
| <a name="output_graphql_api"></a> [graphql\_api](#output\_graphql\_api) | The AppSync GraphQL API. |
| <a name="output_machine_auth"></a> [machine\_auth](#output\_machine\_auth) | Client for the client\_credentials flow, when enable\_machine\_auth is true. |
| <a name="output_notification_topic_arn"></a> [notification\_topic\_arn](#output\_notification\_topic\_arn) | SNS topic TEAM publishes request notifications to. |
| <a name="output_saml_application"></a> [saml\_application](#output\_saml\_application) | Values for the IAM Identity Center SAML application that fronts TEAM. Map the Subject to ${user:subject} (format persistent) and add an attribute Email = ${user:email} (format basic). |
| <a name="output_table_names"></a> [table\_names](#output\_table\_names) | DynamoDB table names by model. |
| <a name="output_user_pool_id"></a> [user\_pool\_id](#output\_user\_pool\_id) | ID of the Cognito user pool. |
<!-- END_TF_DOCS -->

## 🔄 Following upstream

Everything copied or generated from upstream is refreshed by two scripts, so a new TEAM release is
a rerun and a diff:

```sh
git -C upstream fetch --tags && git -C upstream checkout <tag>
tools/sync-upstream.sh upstream   # Lambda sources, state machines, the compiled API, UPSTREAM
tools/build-lambdas.py            # the zips in lambda/dist; --lock refreshes the dependency pins
tools/build-lambdas.py --check    # what CI runs: the zips match the sources and the pins
terraform init -backend=false && terraform test
```

| Folder | What it holds | Written by |
|---|---|---|
| `lambda/src/` | The 21 function sources | `tools/sync-upstream.sh` |
| `lambda/dist/` | One zip per function, with its dependencies | `tools/build-lambdas.py` |
| `stepfunctions/` | The 5 state machine definitions | `tools/sync-upstream.sh` |
| `appsync/` | The compiled schema, the mapping templates and the manifest | `tools/sync-upstream.sh`, through `tools/appsync-compile` |
| `tools/lambda-deps/` | Every Python and npm dependency, with its exact version and hash | `tools/build-lambdas.py --lock` |

The zips are committed so that an apply needs neither pip nor npm, and they're reproducible:
rebuilding without a source or pin change gives the same bytes. The scripts don't read upstream's
CloudFormation templates for you, though. After a sync, compare
`amplify/backend/function/*/*-cloudformation-template.json` with `lambda.tf` for new functions,
environment variables and permissions, and `amplify/backend/custom` with the matching `.tf` files.

## 🧪 What CI checks

`.github/workflows/pipeline.yml` runs these jobs on every push to `main` and every pull request to
`main`, with Terraform 1.17.3 and OpenTofu 1.13.11. It has no credentials for an AWS account.

| Job | Runs |
|---|---|
| Format check | `terraform fmt -check -recursive -diff` |
| Validate, for each tool (6 jobs) | `init -backend=false -upgrade` and `validate` in the root, in `modules/delegated-admin` and in `examples/basic` |
| Test, for each tool (2 jobs) | `terraform test` or `tofu test`, which applies the whole module against a mocked AWS provider in four configurations |
| Vendored files match upstream | Checks out upstream at the commit in `UPSTREAM`, regenerates the Lambda sources, the state machines and the API artifacts, and fails on any difference. Then rebuilds every Lambda zip from hash-pinned dependencies and compares the files inside with the committed zips |
| Apply to LocalStack, for each tool (2 jobs) | The [Terratest](https://terratest.gruntwork.io/) suite in `test/`: applies `examples/localstack` to a LocalStack container, checks what exists through the AWS APIs, plans again and destroys |
| Release | On a pull request, says what the merge releases; on `main`, once every job above passes, tags and releases it |

The Terratest suite asks LocalStack, not the plan, whether every table, log group, queue and topic
uses the module's key, whether every function has tracing, the dead-letter queue and its own role,
whether the API has each resolver of the manifest with the right admin roles and no token passed
on, whether the user pool refuses self sign-up and password flows, and whether each state machine's
role is tied to that state machine. It needs the LocalStack image with the paid services, so the
jobs read the token from the repository secret `LOCALSTACK_TOKEN`. A pull request from a fork gets
no secrets, and there the jobs say so and pass without running; anywhere else a missing token fails
them.

What none of this proves:

- LocalStack isn't AWS. It doesn't offer CloudTrail Lake, it accepts a sign-up that AWS would
  refuse, it forgets a state machine's tracing setting, and it doesn't check IAM or key policies the
  way AWS does. A wrong permission still shows only in a real account.
- No job signs in, sends a request or runs a function.
- The module declares `>= 1.8` for both tools, and CI runs only the newest of each.

A third workflow, `.github/workflows/markdown-lint.yml`, lints every Markdown file with the shared
rules in [github-reusable-workflows](https://github.com/agusgonzaleznic/github-reusable-workflows).

All three workflows passed on GitHub on 18 December 2026; the LocalStack apply created and destroyed
316 resources with each tool. On my machine `validate` and the mocked tests also pass on the oldest
releases, Terraform 1.8.5 and OpenTofu 1.8.9, with AWS provider 6.75.0.

## 🤝 Contributing

Issues and pull requests are welcome on
[GitHub](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team). A report from a
real apply is the most useful thing you can send right now. Please install the pre-commit hooks
right after cloning:

```sh
pre-commit install
```

The hooks in `.pre-commit-config.yaml` run `terraform fmt`, `tflint`, `terraform validate`, Trivy,
Checkov and `terraform-docs`, plus general checks (merge conflicts, trailing whitespace, JSON and
YAML syntax, AWS credentials and private keys). They call those tools, so install them and
[pre-commit](https://pre-commit.com/) first. The formatting hooks skip the folders that hold
upstream's files, which stay byte for byte as upstream has them. The hooks also refuse a commit on
`main`, so work on a branch. To run every check on your branch:

```sh
pre-commit run --all-files
```

To run the hooks against OpenTofu instead of Terraform, export `PCT_TFPATH=$(command -v tofu)`.

As of 17 December 2026 every hook passes, Trivy and Checkov included. Seven Checkov checks are
switched off in the code, each with its reason next to it:

| Check | Where | Why it's off |
|---|---|---|
| `CKV_AWS_115`, a concurrency limit for each function | `lambda.tf` | Reserving concurrency for 21 functions can exceed a new account's quota and would throttle sign-in |
| `CKV_AWS_117`, functions inside a VPC | `lambda.tf` | The functions only call AWS APIs. A VPC would add NAT or endpoints and protect nothing |
| `CKV_AWS_272`, code signing | `lambda.tf` | It needs a signing profile and signed zips, which you would have to own |
| `CKV_AWS_109`, `CKV_AWS_111` and `CKV_AWS_356`, wildcard resources | `kms.tf` | The document is the key's own policy, where the only resource is the key |
| `CKV_AWS_356`, wildcard resources | `lambda.tf` | The pre token generation function reads Identity Center on every resource, as upstream grants it |
| `CKV_SECRET_6`, a high-entropy string | `lambda.tf` | It's `team06dbb7fcPreTokenGeneration`, the folder name upstream gives a function |

Neither scanner reported the wildcard IAM statements listed
[above](#-where-it-differs-from-upstream), which `lambda.tf` and `stepfunctions.tf` build from
lists. A pass says nothing about them.

To run the LocalStack suite yourself, start LocalStack with your own auth token and run the tests:

```sh
LOCALSTACK_AUTH_TOKEN=... localstack start -d
cd test && go test -v -timeout 45m ./...
```

Set `TERRAFORM_BINARY=tofu` to run it with OpenTofu.

A change to `lambda/src`, `stepfunctions` or `appsync` belongs upstream, not here: the next sync
would overwrite it, and the "Vendored files match upstream" job fails on it.

## 🔁 How a release happens

The merge of a pull request is the release. Nobody pushes a tag by hand.

```mermaid
flowchart TD
    A["Open a pull request"] --> B{"Does it change the module's .tf files,<br/>the vendored folders, modules/, examples/,<br/>tools/, test/, README.md, LICENSE or release.yml?"}
    B -->|no| C["Merge: nothing is released"]
    B -->|yes| D["Merge to main"]
    D --> E["Format check, validation, tests and<br/>the vendored files check pass on main"]
    E --> F["The Release job tags the next minor version,<br/>or the next major one with the label breaking"]
    F --> G["release.yml publishes the GitHub release"]
    G --> H["The Terraform Registry reads the tag<br/>through the repository webhook"]

    classDef default fill:#FFFFFF,stroke:#89909F,color:#1A1D23
    classDef decide fill:#E9EAED,stroke:#555D6D,color:#1A1D23
    classDef outcome fill:#FFFFFF,stroke:#DE3412,stroke-width:2px,color:#1A1D23
    class B decide
    class H outcome
```

- Every pull request gets the check `Release / Check the version`, which says what its merge
  releases. The registry shows this README, so a change to it is released too.
- The version comes from the newest tag. The first one is `v0.1.0`, while the module is unproven in a
  real AWS account; a pull request with the label `breaking` then takes it to `v1.0.0`.
- A new upstream release that changes inputs, outputs or resource names gets the label `breaking`.
- The release notes list the pull requests merged since the previous tag.

## 📚 Documentation

| Document | What it holds |
|---|---|
| [Architecture](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/docs/architecture.md) | The parts, how a request flows from sign-in to revoke, how the vendored files are generated, and why |
| [Development](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/docs/development.md) | Tools, validate, the mocked and LocalStack tests, pre-commit, CI and the release |
| [Security posture](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/docs/security-posture.md) | What is in and out of scope for a report, and what the module already does |
| [Security review](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/docs/security.md) | The review of 17 December 2026, its findings and their status |
| [Design review](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/docs/design-review.md) | The main design decisions and their reasons |
| [Lessons learned](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/docs/lessons-learned.md) | What building it taught |
| [Asset provenance](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/docs/assets-provenance.md) | Where the emblem, the vendored files and the Lambda zips come from, and their licences |

## 💛 Support this project

The module is free and stays free. If it saved you an afternoon, there are two easy ways to say
thanks: star the repo, or send a coffee. Ko-fi is a one-off, and GitHub Sponsors can be monthly or
one-time, with a custom amount.

<div align="center">
<br>

[![Ko-fi](https://img.shields.io/badge/Ko--fi-one--off-555D6D?style=for-the-badge&labelColor=1A1D23&logo=kofi&logoColor=FAFAFA)](https://ko-fi.com/agusgonzaleznic)
[![GitHub Sponsors](https://img.shields.io/badge/GitHub_Sponsors-monthly-555D6D?style=for-the-badge&labelColor=1A1D23&logo=githubsponsors&logoColor=FAFAFA)](https://github.com/sponsors/agusgonzaleznic)
<br>
[![website](https://img.shields.io/badge/website-agusgonzaleznic.com-555D6D?style=for-the-badge&labelColor=1A1D23)](https://agusgonzaleznic.com)
[![GitHub](https://img.shields.io/badge/GitHub-agusgonzaleznic-555D6D?style=for-the-badge&labelColor=1A1D23&logo=github&logoColor=FAFAFA)](https://github.com/agusgonzaleznic)
[![LinkedIn](https://img.shields.io/badge/LinkedIn-agusgonzaleznic-555D6D?style=for-the-badge&labelColor=1A1D23)](https://www.linkedin.com/in/agusgonzaleznic)

<br>

<sub>Built in Berlin by <b>Agustin Gonzalez Nicolini</b>. I work on engineering leadership and write
about it at <a href="https://agusgonzaleznic.com">agusgonzaleznic.com</a>.</sub>

</div>

---

## 📄 Licence

Apache License 2.0. See [`LICENSE`](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/LICENSE).

The Lambda sources, the state machine definitions and the GraphQL schema come from
[aws-samples/iam-identity-center-team](https://github.com/aws-samples/iam-identity-center-team),
which Amazon publishes under MIT No Attribution. [`NOTICE`](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/NOTICE)
lists which folders they are. TEAM is an AWS sample, and this module isn't affiliated with AWS.
