# Security posture

How to report a vulnerability is set out in the shared [security
policy](https://github.com/agusgonzaleznic/.github/blob/main/SECURITY.md). This page covers what is
specific to this module: what helps in a report, what is in and out of scope, what the module
already does, and the positions it has accepted, so that nobody spends time reporting something
already known. The review this rests on is in [`security.md`](security.md).

The module creates, in one AWS account, the backend of TEAM: a service that grants people
permission sets on the accounts of an AWS organization. Whoever controls that account, or TEAM's
data in it, can give themselves access to every account. The module has never been applied to a
real AWS account (status on 18 December 2026), so everything below describes the code, the
emulator runs and the mocked tests, not a deployment.

## What helps in a report

- The module version or commit, and whether it still happens on the latest one.
- Terraform or OpenTofu and its version, and the AWS provider version.
- The inputs that matter (`enable_machine_auth`, `saml_metadata_url`, `cloudtrail_event_data_store_arn`,
  `custom_domain`), never their secret values.
- For a run-time problem: which part (sign-in, API, a function, a state machine), the request's
  status, and the error from CloudWatch Logs with tokens, e-mail addresses and account IDs removed.
- Whether the problem is in this module's code (`*.tf`, `modules/`, `tools/`, the workflows) or in
  upstream's code copied unmodified into `lambda/src`, `stepfunctions` and `appsync`. The second
  belongs upstream too.
- What an attacker gains, and what they must already hold to gain it.

## In scope

- **The IAM the module writes**: every role, trust policy and policy in `*.tf`, including the scoping
  of the state machine roles and the KMS key policy in `kms.tf`.
- **The generated API's wiring**: how `appsync.tf` renders the templates, the admin role list, the
  placeholders, and the change `tools/appsync-compile/compile.js` makes to the generated templates.
- **Cognito settings**: sign-up, client flows, token lifetimes, the SAML provider and the machine
  client.
- **Encryption and retention** of the tables, topic, queue, log groups and event data store.
- **Tooling**: `tools/sync-upstream.sh`, `tools/build-lambdas.py` and `tools/deploy-frontend.sh`,
  including what they install and run.
- **Supply chain and release**: the committed Lambda zips and their locks in `tools/lambda-deps/`, the
  compile tool's lock, the workflows in `.github/workflows/`, and the path from a merge to a tag.

## Out of scope

- **Upstream's code and design.** The Lambda functions, the state machines, the GraphQL schema and
  its authorization rules come from
  [aws-samples/iam-identity-center-team](https://github.com/aws-samples/iam-identity-center-team)
  unmodified. Report those upstream. A report that this module wires them in an unsafe way is in
  scope.
- **The web app.** It is upstream's React app, built and published by a script, not part of the plan.
  The script itself is in scope.
- **Who can already administer the TEAM account.** Write access to that account is in effect
  administrator access to the organization ([accepted positions](#known-and-accepted-positions)).
- **AWS services, Terraform, OpenTofu, the AWS provider and LocalStack.** Report those to their
  owners.
- **The caller's own inputs and state.** The person applying the module chooses the inputs and holds
  the state. A value they chose is not a trust boundary; the state can hold the machine client's
  secret.

## What the module already does

- **No administrator build role.** Terraform creates every resource with the identity it runs as.
  Upstream's Amplify service role with `AdministratorAccess`, and its source repository, do not
  exist here.
- **Federated sign-in only.** Self sign-up is off. The web client allows the code flow and the
  refresh flow only, with 60-minute access and id tokens. The default hosted UI domain is built
  from a hash of the account ID, not the ID itself.
- **No caller token behind the API.** The generated Lambda invoke templates no longer pass the HTTP
  request, so the caller's token never reaches a function or its logs. The compile fails if any
  template still refers to `$ctx.request`. Introspection is off.
- **Roles tied to their user.** Each state machine role can be assumed only for its own state
  machine, and the data source role only for this API (`aws:SourceArn`). The grant and revoke state
  machines may change only roles under `role/aws-reserved/sso.amazonaws.com/`. CloudTrail Lake
  queries are limited to TEAM's event data store. Function policies name each table's ARN instead
  of upstream's wildcards. The API logging role cannot create a log group.
- **One customer managed key**, with rotation, for the tables, the topic, the queue, the function
  settings, every log group and the event data store. Through the services, a grant only when an
  AWS service asks on the caller's behalf; the account statement (`kms:*`) still lets IAM allow
  direct use. The event data store has termination protection by default.
- **Nothing dropped silently.** Stream records that fail every retry, and asynchronous invocations
  that fail, go to an encrypted dead-letter queue.
- **Retention and protection.** Log groups keep 365 days by default; tables and the user pool have
  deletion protection and the tables point-in-time recovery, all on by default.
- **Reproducible vendored files.** Python dependencies are pinned by wheel hash and npm ones by lock
  file, both installed without lifecycle scripts. CI rebuilds every vendored file from upstream's
  commit and every zip from the locks, and fails on any difference.
- **A guarded frontend build.** `tools/deploy-frontend.sh` refuses an upstream checkout at the wrong
  commit, installs without lifecycle scripts, and offers `--build-only` for a shell without
  credentials.
- **CI without cloud credentials.** No workflow can reach an AWS account. Workflows have read-only
  default permissions, pin every action and shared workflow to a full SHA, and pass the LocalStack
  token only to the two steps that need it. The LocalStack image is pinned by digest.

## Known and accepted positions

These come from the security review of 17 December 2026 and from upstream's design. They are
open, not forgotten. The README's "Security model" section says the same to users.

- **The TEAM account is as sensitive as the organization.** Anyone who can write to the `requests`,
  `Eligibility` or `Approvers` tables, change or pass a state machine's or function's role, change
  the user pool, its SAML provider or the pre token generation function, or deploy to the Amplify
  app, can give themselves any permission set on any account.
- **Every signed-in user sees a lot.** Upstream's API lets any signed-in user subscribe to every
  request, and list all Identity Center users and groups, all accounts and all eligibility policies.
- **Approvers who can request.** The only guard against approving one's own request compares e-mail
  addresses in the router. Someone who is both requester and approver for an account can turn a
  colleague's rejection of their request into an approval.
- **`enable_machine_auth`.** Its client secret makes the holder a TEAM administrator. Anyone allowed
  `cognito-idp:DescribeUserPoolClient` on the pool, or able to read the Terraform state, can read it.
- **Session log queries.** Upstream builds the CloudTrail Lake query by joining strings, and any
  signed-in user can create a session record. The module limits the reach to TEAM's event data
  store and the cost of the queries.
- **Function logs.** Four upstream functions print their event. For the two behind the API the token
  is gone from it; who called and with which arguments are still logged.
- **Destroy during a session.** Removing access is a step of the running grant execution. Stopping
  it or destroying the state machines leaves the account assignment in place.
- **A user may be able to change their own e-mail attribute.** Left open on purpose; see
  [finding 19 of the review](security.md#19-users-may-be-able-to-change-their-own-e-mail-attribute).
- **Third-party packages inside the zips have not been read.** They are pinned and rebuilt, not
  reviewed.
- **Wildcards kept from upstream.** `ses:SendEmail` on every identity; read actions on Identity
  Center, Organizations and the identity store, `iam:Get*` and `iam:List*`, and
  `sso:CreateAccountAssignment` and `sso:DeleteAccountAssignment`, all on `*`. Neither Trivy nor Checkov reported them,
  because `lambda.tf` and `stepfunctions.tf` build those statements from lists.
- **Never applied to AWS.** The KMS key policy and the IAM scoping have not met real AWS, which may
  find them too strict. LocalStack, as CI runs it, does not enforce IAM or key policies.
