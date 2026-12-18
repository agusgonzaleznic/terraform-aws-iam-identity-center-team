# Architecture

The design authority for terraform-aws-iam-identity-center-team: the parts the module creates, how a
request moves through them from sign-in to revoke, how the files copied or generated from upstream
are produced, and the reason for each choice where the code, a comment or the README gives one. The
[README](https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team/blob/main/README.md)
covers using the module, [`development.md`](development.md) building, testing and releasing it.
Paths are relative to the repository root.

> **Status, 18 December 2026.** The module has never been applied to a real AWS account. It has been
> applied to LocalStack, an emulator, and against a mocked AWS provider. Nobody has signed in, sent a
> request, approved one or been granted access through it. Everything on this page about run-time
> behaviour describes what the code and upstream's code say, not what was observed in AWS.
> [Section 10](#10-not-verified) lists what that leaves open.

## 1. Overview

The module deploys [TEAM](https://github.com/aws-samples/iam-identity-center-team) (Temporary
Elevated Access Management for IAM Identity Center) as ordinary Terraform resources. Upstream
deploys it with shell scripts and one CloudFormation stack that creates an Amplify app with the
`AdministratorAccess` policy; the Amplify build then generates and deploys the backend. This module
creates that backend directly.

- **Upstream code, unmodified.** The Lambda sources, the Step Functions definitions and the GraphQL
  schema are upstream's, from release v1.5.2 at commit
  `432b2815da9dc27b40245569f5da0833bd982f71` (the `UPSTREAM` file). One line of the generated
  resolver templates is changed on purpose ([section 4.3](#43-the-one-deliberate-change)).
- **Two tools.** It works with Terraform and OpenTofu from version 1.8 (`versions.tf`), with the AWS
  provider from 6.75.
- **One root module and one submodule.** The root module holds everything in the TEAM account. The
  submodule `modules/delegated-admin` runs in the organization's management account.
- **Size.** The root module has 39 `resource` blocks and 13 `data` blocks, 18 input variables and 9
  outputs. Applied to LocalStack with the `examples/localstack` configuration, which leaves out the
  event data store, the plan creates 316 resources (CI run of 18 December 2026, both tools).

## 2. The parts

| Part | File | What it is |
|---|---|---|
| Sign-in | `cognito.tf` | A Cognito user pool with a hosted UI domain, a web client, the `Admin` and `Auditors` groups, a SAML provider for IAM Identity Center once `saml_metadata_url` is set, and an identity pool whose two roles carry no permissions |
| Pre token generation | `lambda.tf` | The function the user pool calls before it issues a token. It turns the user's Identity Center group membership into the `Admin` and `Auditors` claims |
| API | `appsync.tf` | One AppSync GraphQL API with Cognito user pools as default authorization and IAM as an additional one, 20 data sources, 100 pipeline functions, 66 resolvers, a log group and two IAM roles |
| Data | `dynamodb.tf` | 6 tables (`requests`, `sessions`, `Approvers`, `Eligibility`, `Settings`, `OUAccountsCache`), on demand, with streams where the schema asks for them, point-in-time recovery and deletion protection |
| Functions | `lambda.tf` | 21 Lambda functions on arm64, 18 on Python 3.13 and 3 on Node.js 24, each with its own role and log group, X-Ray tracing, a shared encrypted dead-letter queue, and two stream triggers |
| Workflows | `stepfunctions.tf` | 5 state machines (approval, schedule, grant, revoke, reject), a role each, one log group |
| Notifications | `sns.tf` | One SNS topic, encrypted with the module's key |
| Audit | `cloudtrail.tf` | One CloudTrail Lake event data store for management events, unless an existing one is passed in |
| Encryption | `kms.tf` | One customer managed KMS key with rotation, for the tables, the topic, the queue, the function settings, every log group and the event data store |
| Web app hosting | `hosting.tf` | An Amplify Hosting app and its `main` branch with upstream's rewrites and security headers, without a connected repository |
| Management account | `modules/delegated-admin` | The three delegated administrator registrations TEAM needs |

The React web app is not part of the plan. `tools/deploy-frontend.sh` builds upstream's app against
the module's `frontend` output and uploads it to the Amplify branch.

## 3. How a request flows

```mermaid
flowchart TD
  U["A person in IAM Identity Center"] -->|"SAML"| COG["Cognito user pool"]
  COG --> PTG["Pre token generation:<br/>groups become Admin and Auditors claims"]
  PTG --> WEB["The web app on Amplify Hosting"]
  WEB -->|"GraphQL with the user pool token"| API["AppSync API"]
  API -->|"createRequests"| REQ["requests table"]
  REQ -->|"stream"| RT["Router function"]
  RT --> D{"Status and<br/>approval needed?"}
  D -->|"pending, approval needed"| APP["Approval state machine"]
  D -->|"pending, no approval needed;<br/>or approved"| SCH["Schedule state machine"]
  D -->|"rejected or cancelled"| REJ["Reject state machine"]
  D -->|"revoked"| RV["Revoke state machine"]
  APP -->|"an approver updates the request"| REQ
  SCH --> GR["Grant state machine:<br/>sso:CreateAccountAssignment"]
  GR -->|"when the time is up"| RV
  RV --> END["sso:DeleteAccountAssignment"]
  API -->|"createSessions"| SES["sessions table"]
  SES -->|"stream, INSERT only"| LG["getLogs function"]
  LG --> CT["CloudTrail Lake query"]

  classDef default fill:#FFFFFF,stroke:#89909F,color:#1A1D23
  classDef decide fill:#E9EAED,stroke:#555D6D,color:#1A1D23
  classDef outcome fill:#FFFFFF,stroke:#DE3412,stroke-width:2px,color:#1A1D23
  class D decide
  class END outcome
```

### 3.1 Sign-in

1. A person opens the IAM Identity Center application, which sends them to Cognito's hosted UI over
   SAML. The SAML provider is named `IDC` and maps the `Email` attribute to `email`.
2. The user pool does not allow self sign-up (`allow_admin_create_user_only = true`). A user exists
   only because they arrived from Identity Center or an administrator created them.
3. Before Cognito issues the token, it calls the pre token generation function. The function reads
   the `Settings` table and the identity store, and adds the `Admin` or `Auditors` group when the
   user belongs to the Identity Center group named in `team_admin_group` or `team_auditor_group`.
4. The web client allows the authorization code flow only, with `ALLOW_REFRESH_TOKEN_AUTH` as its
   one explicit flow. Access and id tokens last 60 minutes, refresh tokens one day.

The identity pool exists because upstream's Amplify client library still exchanges the user pool
tokens for credentials after sign-in (comment in `cognito.tf`). Its two roles have no policies; the
generated resolvers refer to them by name.

### 3.2 A request

The web app calls the API with the user's token. A requester creates an item in the `requests`
table through `Mutation.createRequests`. Every change to a request reaches
the router through the table's stream (`aws_lambda_event_source_mapping.router_requests`, batches of
10, three retries, failed batches split, a record that fails every retry kept in the dead-letter
queue).

### 3.3 Approval, schedule, grant and revoke

The router reads the request's status and the account's eligibility and approver settings, then
starts one state machine (`invoke_workflow` in `lambda/src/teamRouter/index.py`):

| Request | State machine |
|---|---|
| `pending`, approval needed | approval: notifies the approvers and waits; a request left pending past its time expires |
| `pending`, no approval needed | schedule |
| `approved` by someone other than the requester | schedule: waits for the start time, then starts grant |
| `rejected` by someone other than the requester, or `cancelled` | reject: notifies the requester |
| `revoked` | revoke |
| `approved` or `rejected` by the requester | none: the router sets the request to `error` |

The grant state machine calls `sso:CreateAccountAssignment`, waits for the session's duration and
starts the revoke state machine, which calls `sso:DeleteAccountAssignment`. The state machines call
the `teamStatus` and `teamNotifications` functions; notifications go out through SNS, SES or Slack,
as the `Settings` table says. Everything a state machine needs arrives in the execution input the
router builds, so the definitions stay unmodified.

Removal is a step of the running grant execution. If that execution is stopped, or the state
machines are destroyed during a session, the account assignment stays until somebody deletes it.

### 3.4 Session records and audit

A session record in the `sessions` table reaches the `getLogs` function through the table's stream,
filtered to `INSERT` events. The function starts a CloudTrail Lake query for what the user did
during the session. `queryLogs` reads the results for the web app. Both may query only the one
event data store TEAM uses: the one the module creates, or the one passed in
`cloudtrail_event_data_store_arn`.

## 4. The generated API

### 4.1 Compiling the schema offline

Upstream describes the API with an Amplify (Gen 1) GraphQL schema that uses directives such as
`@model` and `@auth`. The Amplify CLI expands it into resolvers while it deploys, so the resolvers
are in no file upstream publishes. `tools/appsync-compile/compile.js` runs the same expansion
offline, without an AWS account and without the Amplify CLI:

- **Transformer versions.** `@aws-amplify/graphql-transformer` 2.5.3 with
  `@aws-amplify/graphql-transformer-core` 3.6.2 and `aws-cdk-lib` 2.279.0, pinned in
  `tools/appsync-compile/package.json` and its lock file. The Amplify CLI runs 1.8.7, which
  compiles with no `aws-cdk-lib` newer than 2.251.0; the comment in `compile.js` and
  [`design-review.md`](design-review.md#compile-the-schema-offline) give the reason for the move
  and what it changes in the generated API.
- **Upstream's web app.** The compile keeps the filter type name `ModelrequestsFilterInput` that
  the web app declares, and stops unless every operation the web app sends validates against the
  compiled schema.
- **Feature flags.** The values of upstream's `amplify/cli.json`, among them
  `useSubUsernameForDefaultIdentityClaim: true` and `secondaryKeyAsGSI: true`. Flags the file does
  not set take the CLI's default for existing projects.
- **Upstream's resolver overrides** in `amplify/backend/api/team/resolvers` are grouped into slots
  the way the CLI groups them.

The output in `appsync/` is the compiled `schema.graphql`, 336 VTL templates under
`appsync/templates/`, and `manifest.json` with 6 tables, 21 data sources, 101 pipeline functions
and 67 resolvers. `appsync.tf` and `dynamodb.tf` loop over the manifest.

### 4.2 Placeholders

The templates hold `__TOKEN__` placeholders where a deployed value belongs. `appsync.tf` replaces
them with a chain of `replace()` calls, not with `templatefile()`, because VTL's `${...}` and `$`
syntax clashes with Terraform's template syntax. The placeholders in the committed templates, with
their number of occurrences:

| Placeholder | Occurrences | Replaced with |
|---|---|---|
| `__ACCOUNT_ID__` | 134 | The account ID |
| `__ADMIN_ROLES__` | 67 | A list of Lambda execution role names |
| `__AUTH_ROLE_NAME__` | 67 | The identity pool's authenticated role |
| `__UNAUTH_ROLE_NAME__` | 67 | The identity pool's unauthenticated role |
| `__IDENTITY_POOL_ID__` | 67 | The identity pool ID |
| `__API_ID__` | 52 | The API ID |
| `__TABLE_PREFIX__` | 28 | `<name>-`, the table name prefix |

`appsync.tf` also replaces `__PARTITION__`, which no committed template contains. A mocked test
fails when any `__[A-Z_]+__` is left after rendering, and the Terratest suite checks the same on
what LocalStack stores.

**Admin roles.** The generated resolvers let a caller signed with IAM skip the per-record owner and
group checks when its identity is `:assumed-role/<role name>/`. Those names must be the Lambda
**execution role names** (`<name>-<Short>-lambda`), not function names. `appsync.tf` lists the
roles of the functions whose `api_access` is not empty: 7 of the 21. A mocked test asserts this,
and the Terratest suite checks that every resolver names the router's role and none names the pre
token generation function.

### 4.3 The one deliberate change

The transformer's Lambda invoke template passes the whole HTTP request to the function, headers
included, so the caller's token reaches every function behind the API. Four of upstream's functions
print their event to CloudWatch Logs, two of them behind the API. No function reads `event.request`, so `compile.js` drops that
line, and fails if a Lambda invoke template lacks it or if any template still contains
`$ctx.request` or `$context.request`.

### 4.4 What is left out

Upstream's schema points `Query.updateRequestData` at a `teamupdateRequest` function that is not in
upstream's repository. `appsync.tf` leaves out every Lambda data source whose function does not
exist, with the pipeline functions and resolvers that use it. That is why 21, 101 and 67 in the
manifest become 20, 100 and 66 in the API. A mocked test asserts that this one resolver is the only
one missing.

## 5. Vendored artifacts and how they are generated

| Folder | What it holds | Written by |
|---|---|---|
| `lambda/src/` | 21 function sources (`index.py`, or `index.js` with `package.json`) | `tools/sync-upstream.sh` |
| `lambda/dist/` | 21 zips, one per function, with its third-party dependencies | `tools/build-lambdas.py` |
| `stepfunctions/` | 5 state machine definitions | `tools/sync-upstream.sh` |
| `appsync/` | The compiled schema, 336 templates, the manifest | `tools/sync-upstream.sh` through `tools/appsync-compile` |
| `tools/lambda-deps/` | The Python lock with wheel hashes, and an npm lock for each of the 3 Node.js functions | `tools/build-lambdas.py --lock` |
| `UPSTREAM` | Repository, commit and tag the copy was taken from | `tools/sync-upstream.sh` |

- **`tools/sync-upstream.sh <upstream checkout>`** copies the function sources, extracts each state
  machine's `Definition` from upstream's CloudFormation template with `jq -S`, and fails if a
  definition still holds a CloudFormation intrinsic (`Ref` or `Fn::`). It then installs the compile
  tool with `npm ci --ignore-scripts` and runs it, and writes `UPSTREAM`.
- **`tools/build-lambdas.py`** builds the zips for Lambda arm64 and Python 3.13
  (`manylinux2014_aarch64`, binary wheels only, `--require-hashes`). Five Python functions import a
  third-party package (`requests`, `requests-aws-sign` or `slack_sdk`); packages the Lambda runtime
  already ships, such as `boto3`, are left out. Node.js dependencies are installed with
  `npm ci --omit=dev --ignore-scripts`. Entries are sorted with a fixed timestamp, so a rebuild
  without a source or lock change gives the same bytes. `--check` rebuilds elsewhere and compares
  the files inside each committed zip by name and SHA-256.
- **`tools/deploy-frontend.sh [--build-only] <upstream checkout> <frontend.json>`** refuses an
  upstream checkout at any other commit than `UPSTREAM`, copies the app out with `git archive`,
  writes `src/aws-exports.js` and `src/parameters.json` from the `frontend` output, builds with
  `npm ci --ignore-scripts`, and publishes the zip through `amplify create-deployment` and
  `start-deployment`.

The scripts do not read upstream's CloudFormation templates for new functions, environment
variables or permissions. After a sync, those are compared with `lambda.tf` and the other `.tf`
files by hand (README, "Following upstream").

## 6. Encryption and IAM

**The key.** `kms.tf` follows the pattern of AWS managed keys: any principal of the account may use
the key through DynamoDB, SNS, SQS or Lambda (`kms:ViaService`), when its own IAM policy lets it use
that service's resource. The policy also gives the account `kms:*`, which hands the key to IAM: a
principal whose IAM policy allows KMS actions on it, such as an administrator, uses it directly. CloudWatch Logs and CloudTrail use it through their
own service principals, limited to this account's log groups and to this account. The statement that
allows `kms:CreateGrant` through the services needs `kms:GrantIsForAWSResource`; the account statement
still lets IAM allow it directly. The two functions that query the event data store, `teamgetLogs`
and `teamqueryLogs`, get `kms:Decrypt` and `kms:GenerateDataKey` on the key in their IAM policies,
because CloudTrail Lake requires them to query an encrypted store. The comment in `kms.tf` states what the
key does not do: it adds no separation between principals inside the account.

**Roles.**

| Role | Trust | Notable limits |
|---|---|---|
| One per function | `lambda.amazonaws.com` | Logs only to its own log group; table actions on the ARNs of the tables it uses; `appsync:GraphQL` only on the root types in its `api_access` |
| One per state machine | `states.amazonaws.com`, with `aws:SourceArn` equal to its own state machine | Grant and revoke may change only roles under `role/aws-reserved/sso.amazonaws.com/` |
| API data sources | `appsync.amazonaws.com`, with `aws:SourceArn` equal to this API | The six tables and the Lambda data sources' functions |
| API logging | `appsync.amazonaws.com` for this account's APIs | Writes to its own log group, cannot create one |
| Identity pool (two) | `cognito-identity.amazonaws.com` for this identity pool | No policies |

Wildcard resources remain where upstream grants them: read actions on Identity Center,
Organizations and the identity store, `iam:Get*` and `iam:List*`, `ses:SendEmail`,
`sso:CreateAccountAssignment` and `sso:DeleteAccountAssignment`, log delivery and X-Ray. The README's "Where it differs from upstream"
lists each difference from upstream's permissions.

## 7. The delegated-admin submodule

`modules/delegated-admin` runs in the organization's management account. It registers the TEAM
account (`team_account_id`, validated as 12 digits) as delegated administrator for
`account.amazonaws.com`, `cloudtrail.amazonaws.com` and `sso.amazonaws.com`, as upstream's
`deployment/init.sh` does. It does not enable trusted access for those services, because that list
belongs to whatever manages the organization (comment in the file). It needs AWS provider 6.0 or
later.

## 8. From zero to sign-in

One apply is not enough, because the SAML application and the Cognito SAML provider each need a
value the other produces:

1. In the management account: trusted access for the three services, then `modules/delegated-admin`.
2. In the TEAM account: apply with `saml_metadata_url = null`. The web client then offers `COGNITO`.
3. In the Identity Center console: a custom SAML 2.0 application from the `saml_application` output.
   Identity Center has no API for custom SAML applications, so this step is by hand.
4. Apply again with the application's metadata URL in `saml_metadata_url`. The web client then
   offers only `IDC`.
5. Build and publish the web app with `tools/deploy-frontend.sh`.

## 9. Design decisions

| Decision | Reason |
|---|---|
| Native resources instead of CloudFormation and an Amplify build | Upstream's build runs with `AdministratorAccess` and creates resources that are in no file a reviewer can read beforehand. Here every resource is in a plan |
| Compile the schema offline with transformer 2.5.3 | 1.8.7, the release the Amplify CLI runs, compiles with no `aws-cdk-lib` free of open advisories. The four broken mutations once blamed on 2.5.3 (commit `cb7d319`) came from a template name collision in `compile.js`, now handled |
| `__TOKEN__` placeholders and `replace()` | VTL syntax clashes with `templatefile()` |
| The pre token generation function declared apart from the other 20 | The user pool needs that function, and the others need the API, which needs the user pool. One `for_each` would be a cycle. It also gets neither the API's ID nor its URL, which its code does not use |
| Floor of 1.8 for Terraform and OpenTofu | The mocked tests use `mock_provider`, which needs Terraform 1.7 and OpenTofu 1.8. The first commit required Terraform 1.17; `be6547b` lowered it |
| Committed Lambda zips | An apply needs neither pip nor npm. CI rebuilds them from hash-pinned dependencies and compares |
| One customer managed key | A key the owner controls, audits and can disable, for everything at rest; it replaced a key that covered only the Step Functions log group (`be6547b`) |
| No Identity Center application, trusted access or custom domain association in Terraform | No API for the first; the other two belong to whoever manages the organization or the domain |
| Upstream's code left unpatched | A change in `lambda/src`, `stepfunctions` or `appsync` would be overwritten by the next sync, and the vendored-files check fails on it |

## 10. Not verified

What only an apply to a real AWS account can show, and which nobody has observed:

- Sign-in through Identity Center, the pre token generation claims, and the web app talking to the
  API.
- A request through approval, schedule, grant and revoke, and any notification.
- The KMS key policy and the IAM scoping, in particular the limit to
  `role/aws-reserved/sso.amazonaws.com/*`. LocalStack, as CI runs it, does not enforce IAM or key policies. Both
  may turn out too strict.
- The run-time effect of the transformer change on a live API, and the upgrade from v0.5.0 through
  the `moved` blocks in `appsync.tf`.
- CloudTrail Lake: LocalStack does not offer it, so the event data store and its queries have
  never been created or run.
- Self sign-up being refused: LocalStack accepts a sign-up that AWS would refuse, so only the
  setting is checked.
- Whether the Step Functions tracing setting plans clean on AWS. LocalStack drops it, so a second
  plan there shows 5 updates, which the Terratest suite ignores.
- CI runs only the newest Terraform and OpenTofu. The oldest releases (1.8.5 and 1.8.9) were run by
  hand on 17 December 2026, not in CI.
