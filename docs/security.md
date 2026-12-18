# Security review

**Reviewed:** 17 December 2026, at commit `be6547b` (branch `feat/native-terraform-module`), before
the repository's first pull request. **Verdict:** do not publish as it is. **Fixed in:** commit
`cb7d319`, the same day. **Scope:** the module at that commit; its findings touch the `.tf` files, the generated API, the
tools in `tools/` and CI. Upstream's Lambda code, state machines and schema are not patched by the module.

**Method.** One review read the module at `be6547b` and reported its findings with the verdict
above. It recorded no severity per finding and no reproductions, so this page gives none. No second review has checked the fixes. Each fix was then
checked by the means listed under it: the compile tool's own failure checks, the mocked tests, the
Terratest suite on LocalStack, and CI. **Nothing was checked in a real AWS account**: the module
has never been applied to one.

**Status after `cb7d319`.** Findings 1 to 12 are fixed in the module or its tooling. Findings 13
to 18 come from upstream's design or code, which the module does not patch; they are documented in
the README's "Security model" section, and 17 is narrowed by fix 6. Finding 19 is **open** on
purpose, with the reason given below.

## Threat model

TEAM grants people permission sets on the accounts of an AWS organization. The module deploys its
backend into one account, the TEAM account, which is delegated administrator for IAM Identity
Center.

| Vector | Realistic? |
|---|---|
| A signed-in TEAM user reaching data or actions beyond their role, through the API | **Yes.** Every person assigned to the Identity Center application can sign in |
| A requester who is also an approver for the same account | **Yes.** Approver groups are built by the organization |
| A principal in the TEAM account with write access to TEAM's tables, functions, state machines, user pool or hosting | **Yes**, and it is equal to organization administrator |
| Another state machine, API or service in the TEAM account borrowing TEAM's roles | **Yes**, where trust policies are not tied to their resource |
| Tokens or identities leaking into logs | **Yes.** Four upstream functions print their event |
| A committed zip or template that does not come from its source | **Yes.** Review cannot see inside a zip |
| Lifecycle scripts of npm dependencies running where credentials are | **Yes**, in the frontend build |
| The person applying the module and their Terraform state | **No.** They choose the inputs and hold the state |

## Findings

| # | Finding | Status |
|---|---|---|
| 1 | The compile tool let one template replace another, which broke four mutations | fixed |
| 2 | The caller's token was passed to every function behind the API | fixed |
| 3 | API introspection was on | fixed |
| 4 | State machine and data source roles could be given to any state machine or API in the account | fixed |
| 5 | The grant and revoke state machines could change any IAM role in the account | fixed |
| 6 | CloudTrail Lake queries were allowed on every event data store | fixed |
| 7 | The AppSync logging role could create log groups | fixed |
| 8 | `kms:CreateGrant` was open to any principal of the account through the services; the event data store used neither the module's key nor termination protection | fixed |
| 9 | The web client allowed Cognito's default sign-in flows | fixed |
| 10 | The default hosted UI domain contained the account ID | fixed |
| 11 | Stream records that failed every retry were dropped | fixed |
| 12 | Vendored dependencies and files could not be proven to come from their sources | fixed |
| 13 | Write access to TEAM's resources is organization administrator access | documented (upstream design) |
| 14 | Every signed-in user can read every request, user, group, account and eligibility policy | documented (upstream) |
| 15 | A requester who is also an approver can turn a colleague's rejection into an approval | documented (upstream) |
| 16 | `enable_machine_auth` makes anyone who reads the client secret a TEAM administrator | documented (upstream design) |
| 17 | Session log queries are built by joining strings | documented (upstream), narrowed by fix 6 |
| 18 | Destroying the module during a session leaves the access in place | documented (upstream design) |
| 19 | Users may be able to change their own e-mail attribute | **open** |

### 1. The compile tool let one template replace another, which broke four mutations

At `be6547b` the compile tool used `@aws-amplify/graphql-transformer` 2.5.3, and its output put
upstream's `createRequests` validation at the head of the pipelines of `createEligibility`,
`createApprovers`, `createSettings` and `createSessions`, which would have rejected them.

**Fixed.** The tool then pinned 1.8.7, with `@aws-amplify/graphql-transformer-core` 2.11.3 and
`aws-cdk-lib` 2.189.1: the release `amplify-category-api` pins for the Amplify CLI. The API was
regenerated, and two different templates with the same name became a hard error in `compile.js`.
**Verified:** the "Vendored files match upstream" job regenerated that 1.8.7 output from upstream's
commit on 18 December 2026 with no difference. **Not verified:** the effect on a live API. **Later:** after
v0.1.0, `aws-cdk-lib` moved to 2.251.0, the newest release this transformer compiles with, to clear
Dependabot alerts; the regenerated API is identical.

**Root cause, found later.** The transformer was not at fault. 2.5.3 shares one defaults function
between the create mutations and names its template after the first of them,
`Mutation.createRequests.init.1.req.vtl`, which is also the name of upstream's own `createRequests`
check. `compile.js` kept templates in a map keyed by file name, so upstream's check replaced the
shared defaults. The same overwrite put upstream's `updateRequests` check at the head of the other
four update pipelines, which the review did not report. The tool now keeps upstream's slot templates
under `appsync/templates/upstream/` and
runs 2.5.3 again; [`design-review.md`](design-review.md#compile-the-schema-offline) lists what that
changes in the generated API. The collision check stays. **Not verified:** the effect on a live API.

### 2. The caller's token was passed to every function behind the API

The transformer's Lambda invoke template passes the whole HTTP request, headers included, to the
function. Four upstream functions print their event to CloudWatch Logs; for the two behind the API
(`teaminvalidateOUCache` and `teamvalidateRequest`) the caller's token could reach the logs.

**Fixed.** `compile.js` drops the `"request"` line from every Lambda invoke template, fails if a
Lambda invoke template lacks it, and fails if any template still contains `$ctx.request` or
`$context.request`. No upstream function reads `event.request`. **Verified:** the Terratest suite
reads every pipeline function's request template back from LocalStack and fails on `ctx.request`;
it passed with both tools in CI on 18 December 2026. **What it leaves:** the functions still log
who called and with which arguments, for 365 days by default.

### 3. API introspection was on

**Fixed.** `introspection_config = "DISABLED"` in `appsync.tf`. **Verified:** the Terratest suite
asserts it on LocalStack.

### 4. State machine and data source roles could be given to any state machine or API

**Fixed.** Each state machine role trusts `states.amazonaws.com` only with `aws:SourceArn` equal to
its own state machine and `aws:SourceAccount` equal to the account. The data source role trusts
`appsync.amazonaws.com` only with `aws:SourceArn` equal to this API. **Verified:** the Terratest
suite checks that each state machine's trust policy names `aws:SourceArn` and its own ARN. The data
source role's condition is checked by reading the code only. LocalStack, as CI runs it, does not enforce IAM, so
neither condition has been seen to refuse anything.

### 5. The grant and revoke state machines could change any IAM role

Upstream lets them create, change and delete any role in the account. Identity Center needs those
actions when it assigns access into the account the state machine runs in.

**Fixed.** The role-changing IAM actions are limited to
`role/aws-reserved/sso.amazonaws.com/*`, the path of the roles Identity Center manages.
**Verified:** by reading `stepfunctions.tf` only. **Not verified:** against AWS. The limit may turn
out too strict; if a grant into the TEAM account itself fails with an IAM error, this is where to
look.

### 6. CloudTrail Lake queries were allowed on every event data store

**Fixed.** `cloudtrail:StartQuery`, `DescribeQuery` and `GetQueryResults` are limited to the event
data store TEAM uses. **Verified:** by reading `lambda.tf` and by the mocked test that checks the
functions are given the store passed in. LocalStack has no CloudTrail Lake.

### 7. The AppSync logging role could create log groups

**Fixed.** It may only create streams and put events in the encrypted log group the module creates,
so AppSync cannot create a plain one first. **Verified:** by reading `appsync.tf` only.

### 8. KMS grants and the event data store

`kms:CreateGrant` sat in the statement that lets any principal of the account use the key through
the listed services. The event data store used no key of the module and had termination protection
off.

**Fixed.** `kms:CreateGrant` is in its own statement and needs `kms:GrantIsForAWSResource`, so that
statement gives a grant only to an AWS service acting for the caller. A principal whose IAM policy
allows `kms:CreateGrant` on the key can still create one through the account's `kms:*` statement.
The event data store uses the module's key, and `cloudtrail_termination_protection` (default
`true`) turns its termination protection on. AWS lets a principal query an encrypted store only if
it may decrypt with its key, so the roles of `teamgetLogs` and `teamqueryLogs` get `kms:Decrypt` and
`kms:GenerateDataKey` on the key when the module creates the store. The final review on 18 December
found that grant missing; it was added before the first release.
**Verified:** by reading `kms.tf`, `cloudtrail.tf` and `lambda.tf`, and the mocked tests assert the
grant for both functions. LocalStack does not enforce key policies and
has no CloudTrail Lake. **Not verified:** that the key policy lets every service that needs the key
use it in AWS.

### 9. The web client allowed Cognito's default sign-in flows

At `be6547b` the web client set no explicit flows, so Cognito's defaults applied, and no id token
lifetime.

**Fixed.** `explicit_auth_flows = ["ALLOW_REFRESH_TOKEN_AUTH"]`, and id tokens last 60 minutes.
People sign in only through the hosted UI and the SAML provider. **Verified:** the Terratest suite
asserts the single explicit flow, the code flow and both 60-minute lifetimes on LocalStack.

### 10. The default hosted UI domain contained the account ID

**Fixed.** The default prefix is `<name>-` and the first 10 characters of the SHA-256 of the account
ID. That obscures the ID rather than hiding it: a 12-digit number can be found again from 10 hex
characters of its unsalted hash by trying them all. **Verified:** by reading `cognito.tf` only.

### 11. Stream records that failed every retry were dropped

**Fixed.** Both stream triggers send a record that fails every retry to the encrypted dead-letter
queue. **Verified:** the Terratest suite checks the failure destination and three retries on both
triggers.

### 12. Vendored dependencies and files could not be proven to come from their sources

**Fixed.**

- Python dependencies are pinned by the SHA-256 of each wheel in `tools/lambda-deps/python-lock.json`
  and installed with `--require-hashes`. npm dependencies come from lock files, installed with
  `--ignore-scripts`.
- `tools/build-lambdas.py --check` rebuilds every zip and compares the files inside with the
  committed ones by name and SHA-256.
- CI rebuilds everything vendored from upstream's commit and fails on any difference.
- `tools/deploy-frontend.sh` installs the web app with `npm ci --ignore-scripts`.

**Verified:** on 18 December 2026 the CI job regenerated the sources, state machines and API with no
difference and reported "21 zips match their sources and locks" on Linux. **What it leaves:** the
third-party packages inside the zips have been pinned, not read. The frontend build is not run in
CI.

### 13. Write access to TEAM's resources is organization administrator access

Anyone who can write to the `requests`, `Eligibility` or `Approvers` tables, change or pass a state
machine's or function's role, change the user pool, its SAML provider or the pre token generation
function, deploy to the Amplify app, or read the function log groups (see finding 2), can give
themselves any permission set on any account. **Documented.** This is how TEAM works.

### 14. Every signed-in user can read every request, user, group, account and eligibility policy

Upstream's API lets any signed-in user subscribe to every request as it is created and updated, and
list all Identity Center users and groups, all accounts and all eligibility policies. Owner checks
apply to queries, not to these. **Documented.**

### 15. A requester who is also an approver can turn a colleague's rejection into an approval

The only guard against approving one's own request compares e-mail addresses in the router. A person
who is both a requester and a member of the approver group for the same account can turn a
colleague's rejection of their request into an approval, and the record then names the colleague.
**Documented,** with the advice to build approver groups so that nobody approves for an account they
can request.

### 16. `enable_machine_auth` makes anyone who reads the client secret a TEAM administrator

Anyone allowed `cognito-idp:DescribeUserPoolClient` on the pool, or able to read the Terraform
state, can read the secret. **Documented.** The input defaults to `false`, and the output that holds
the secret is marked sensitive.

### 17. Session log queries are built by joining strings

Any signed-in user can create a session record and read the query built from it. **Documented.**
After fix 6 the reach is TEAM's event data store and the cost of the queries.

### 18. Destroying the module during a session leaves the access in place

Removal is a step of the running grant execution. **Documented:** stop that execution or destroy the
state machines, and the account assignment stays until somebody deletes it.

### 19. Users may be able to change their own e-mail attribute

The web client grants the `aws.cognito.signin.user.admin` scope and lists `email` among its write
attributes, so a signed-in user may be able to change their own `email` attribute
in Cognito. TEAM identifies people by e-mail in places, among them the approver check of finding 15.

**Open, on purpose.** The proposed fix, dropping that scope, could leave the user's name blank in
the web app, and the attack was not confirmed without a live user pool. It stays open until it can
be tested in a real account.

## What this review does not cover

- A run in a real AWS account: no sign-in, request, approval, grant or revoke has ever run.
- Upstream's Lambda code and React app, beyond the points above.
- The third-party packages inside the Lambda zips and the web app.
- The shared reusable workflows the CI and release call, beyond their pins.
