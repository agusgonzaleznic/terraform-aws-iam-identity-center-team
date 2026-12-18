# Design review

> ## Status: before the first release, December 2026
>
> There was **no formal design review** of this module before it was built. The one review on
> record is the security review of commit `be6547b` on 17 December 2026; its
> findings and their status are in [`security.md`](security.md). Its design consequences are listed
> [below](#what-the-security-review-changed-in-the-design). This page also records the main design
> decisions and the reason the code, a comment or a commit message gives for each. Where this page
> and the code disagree, the code is the truth; please open an issue.
>
> **Open:** finding 19 of the security review, left open on purpose; and everything that needs a
> real AWS account, listed in [architecture.md](architecture.md#10-not-verified).

## How the design came about

The module was built in six commits on 17 December 2026:

| Commit | What it decided |
|---|---|
| `87644c7` | The backend as native Terraform resources; the API compiled offline; upstream's code unmodified; reproducible Lambda zips; a separate submodule for the management account. Required Terraform 1.17 and AWS provider 6.75 |
| `7e676f6` | Apache-2.0 for the module, MIT-0 kept for the vendored files; CI; pre-commit hooks that skip upstream's folders |
| `be6547b` | Terraform and OpenTofu from 1.8; one customer managed key for everything at rest; tracing and a dead-letter queue for every function; 365-day logs; seven Checkov checks switched off with reasons |
| `cb7d319` | The fixes of the security review |
| `6cb5bf1`, `56bbdd8` | The Terratest suite on LocalStack and its workflow |

## Decisions and their reasons

### Native resources instead of CloudFormation and an Amplify build

Upstream deploys TEAM with shell scripts and one CloudFormation stack. That stack creates an Amplify
app with the `AdministratorAccess` policy, and the Amplify build generates and deploys the backend
from a CodeCommit repository, or from an external repository with a token in Secrets Manager. Most
of what ends up in the account is in no file a reviewer can read beforehand (README, "What this
is"). The module creates the same backend as resources in a plan, with whatever identity runs
Terraform. There is no build role and no source repository.

The cost: no migration path from an existing upstream deployment (names differ), and the module has
to follow upstream by regenerating its copy ([development.md](development.md#following-upstream)).

### Upstream's code stays unmodified

The Lambda sources and state machine definitions are copied byte for byte, and the schema is
compiled, not edited. A change would be overwritten by the next sync, and CI fails on any
difference from upstream's commit. Upstream's weaknesses are documented, not patched (findings 13
to 18 of the security review). The one exception is the line the compile tool removes from the
generated Lambda invoke templates, so the caller's token never reaches a function (finding 2).

### Compile the schema offline, with the transformer the Amplify CLI runs

The API's resolvers exist only after the Amplify CLI expands the schema. `tools/appsync-compile`
runs that expansion without an account, with upstream's feature flags, and writes a manifest and
the templates that `appsync.tf` loops over. The transformer is pinned at 1.8.7, with core 2.11.3,
because that is what `amplify-category-api` pins for the CLI. `aws-cdk-lib` is at 2.251.0, the
newest release that transformer compiles with, and it writes the same files as the CLI's 2.189.1.
The first build used 2.5.3, and the security review found that it generated pipelines that would
have rejected four mutations (finding 1).

### `__TOKEN__` placeholders, replaced with `replace()`

The compiled templates carry placeholders such as `__API_ID__` and `__ADMIN_ROLES__`. `appsync.tf`
fills them with a chain of `replace()` calls instead of `templatefile()`, because VTL's `$` and
`${...}` syntax clashes with Terraform's. A mocked test fails on any placeholder left over.

### Admin roles are execution role names

The generated resolvers let an IAM caller skip owner and group checks when its assumed role is in a
list. That list must hold the functions' execution role names (`<name>-<Short>-lambda`), not the
function names, and only for the functions upstream lets call the API. A mocked test and the
Terratest suite both check this.

### The pre token generation function stands apart

The user pool needs that function, and the other 20 functions need the API, which needs the user
pool. One `for_each` over all 21 would be a dependency cycle. The function is declared on its own and
gets neither the API's ID nor its URL, which its code does not use.

### A floor of 1.8 for Terraform and OpenTofu

The first commit required Terraform 1.17. `be6547b` lowered both tools to 1.8, because the mocked
tests use `mock_provider`, which needs Terraform 1.7 and OpenTofu 1.8. Validate and the mocked
tests passed on Terraform 1.8.5 and 1.17.3 and on OpenTofu 1.8.9 and 1.13.11 when run by hand on
17 December 2026.

### Committed, reproducible Lambda zips

An apply needs neither pip nor npm. Zips are built with sorted entries and a fixed timestamp, from
dependencies pinned by hash, so a rebuild gives the same bytes. CI compares the files inside each zip
with a fresh build, because review cannot see inside a zip.

### One customer managed key

`be6547b` replaced a key that covered only the Step Functions log group with one key for the tables,
the topic, the queue, the function settings and every log group; `cb7d319` added the event data
store. The policy follows AWS managed keys: any principal of the account may use the key through the
listed services, and its account statement (`kms:*`) also lets IAM allow direct use. The comment in
`kms.tf` states that this adds no separation between principals in the account; it gives a key the
owner controls, audits and can disable.

### Seven Checkov checks off, each with its reason

Concurrency limits for 21 functions could exceed a new account's quota and throttle sign-in; a VPC
would add NAT or endpoints and protect nothing; code signing needs a signing profile the caller
would own; the key policy's only resource is the key; and one flagged string is an upstream folder
name. The reasons sit next to each skip in the code.

### What stays outside Terraform

- **The Identity Center application**: Identity Center has no API for custom SAML applications.
- **Trusted access in the organization**: that list belongs to whatever manages the organization.
- **The custom domain association**: `custom_domain` only sets the redirect URLs.
- **The web app**: it is built against the module's outputs, so a script publishes it after the
  apply.

### Tests at three levels, none of them AWS

Mocked tests prove the wiring, LocalStack proves an emulator accepts every request, and CI proves
the vendored files come from upstream. None proves TEAM works once deployed; the README says so in
its status section.

## What the security review changed in the design

| Area | Before `cb7d319` | After |
|---|---|---|
| API generation | Transformer 2.5.3 | 1.8.7, and template name collisions are an error |
| What a function receives | The whole HTTP request, with the token | No request |
| Role trust | Service principal only | Tied to the one state machine or API (`aws:SourceArn`) |
| Grant and revoke IAM | Any role | Roles under `aws-reserved/sso.amazonaws.com` |
| Web client | Cognito's default flows | Refresh only, 60-minute id tokens |
| Failed stream records | Dropped | Dead-letter queue |
| Vendored files | Committed, unchecked | Rebuilt and compared in CI, Python pinned by hash |

## Not yet done

- An apply in a real AWS account, then one request walked through sign-in, approval, grant and
  revoke. The intended version plan follows it: v0.1.0 first, 1.0.0 after that test passes.
- A test of finding 19 against a live user pool.
