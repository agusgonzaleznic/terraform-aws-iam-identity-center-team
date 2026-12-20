# Developing terraform-aws-iam-identity-center-team

This page holds what is specific to this repository: the tools it needs, how to validate and test
it, how to refresh what comes from upstream, what CI runs, how a release happens, and the checklist
to work through before you open a pull request. The general rules live in the shared [contributing
guide](https://github.com/agusgonzaleznic/.github/blob/main/CONTRIBUTING.md), and participation is
governed by the shared [Code of
Conduct](https://github.com/agusgonzaleznic/.github/blob/main/CODE_OF_CONDUCT.md). How to report a
security problem is in the shared [security
policy](https://github.com/agusgonzaleznic/.github/blob/main/SECURITY.md); what this module does and
does not defend against is in [`security-posture.md`](security-posture.md). Where the vendored files
and assets come from is in [`assets-provenance.md`](assets-provenance.md).

Please read [what does not belong here](#what-does-not-belong-here) before you open a pull request
that touches `lambda/`, `stepfunctions/` or `appsync/`.

## Tools

`mise.toml` pins the two versions CI uses:

| Tool | Version | Used for |
|---|---|---|
| Terraform | 1.17.3 | validate, the mocked tests, pre-commit, the Terratest suite |
| OpenTofu | 1.13.11 | the same, with `tofu` |

```bash
git clone https://github.com/agusgonzaleznic/terraform-aws-iam-identity-center-team.git
cd terraform-aws-iam-identity-center-team
mise install
```

Other tools, by task (versions not pinned in the repository unless the table says so):

| Task | Needs |
|---|---|
| Pre-commit | [pre-commit](https://pre-commit.com/), `tflint`, `trivy`, `checkov`, `terraform-docs` |
| Terratest suite | Go (the version in `test/go.mod`), Docker, LocalStack with a paid-services auth token |
| Upstream sync and the API compile | Node.js 22, npm, `jq`, git, a clone of upstream |
| Lambda zips | Python 3 with pip, Node.js with npm |
| Publishing the web app | Node.js, npm, `jq`, `zip`, `curl`, the AWS CLI |

The module declares `>= 1.8` for both tools. On 17 December 2026 validate and the mocked tests were
run by hand on the oldest and newest release of each: Terraform 1.8.5 and 1.17.3, OpenTofu 1.8.9
and 1.13.11. CI runs only the newest.

## Validate

CI validates three folders with each tool:

```bash
for dir in . modules/delegated-admin examples/basic; do
  (cd "$dir" && terraform init -backend=false -input=false -upgrade && terraform validate)
done
```

Replace `terraform` with `tofu` for OpenTofu. After switching between the two tools in the same
folder, run `init` again before `validate` or `test`.

## The mocked tests

`tests/plan.tftest.hcl` applies the whole module against a mocked AWS provider (`mock_provider`):
no credentials, no AWS calls, nothing created. It has 4 runs, each with `command = apply`:

| Run | Checks |
|---|---|
| `first_apply_without_saml` | No SAML provider and a `COGNITO` web client; 6 tables; 20 functions beside the pre token generation one; `Query.updateRequestData` is the only resolver left out; admin roles are execution role names, rendered as a list; no placeholder left in any template |
| `everything_at_rest_uses_the_module_key` | Tables, every log group, function settings, the topic and the queue use the module's key; every function has tracing and the dead-letter queue |
| `with_saml_custom_domain_and_machine_auth` | The custom domain is the redirect URL; the web client offers only `IDC`; the machine client exists |
| `existing_event_data_store` | No event data store is created when one is passed in, and the log functions query the one passed in |

```bash
terraform init -backend=false && terraform test
```

`mock_provider` needs Terraform 1.7 or OpenTofu 1.8, which is why the module's floor is 1.8. The
mocks prove that references, `for_each` keys and manifest lookups resolve. They prove nothing about
what AWS accepts.

## The Terratest suite on LocalStack

`test/localstack_test.go` holds one test, `TestModuleOnLocalStack`. It copies `examples/localstack`
to a temporary folder, applies it to LocalStack under a random name, checks through the AWS APIs
what exists, plans again and destroys. Its 11 subtests:

| Subtest | Checks |
|---|---|
| outputs describe the SAML application | `app_url` is https, and the three SAML values |
| the key rotates | Key rotation is on |
| tables match the schema and use the key | Keys and indexes from the manifest, and the module's key |
| an encrypted table takes and returns an item | A write and a read through the key |
| functions are hardened | One function per folder in `lambda/src`, each with the key, tracing, the dead-letter queue, arm64 and its own role; the two stream triggers keep failed records |
| function log groups are encrypted and expire | Key and retention |
| five state machines log everything | Log level `ALL`, its own role, a trust policy tied to its own state machine |
| the API has every resolver of the manifest | Auth types, introspection off, counts of data sources and functions, no `ctx.request` in function templates, no placeholder, the router's role as an admin role, no pre token generation role |
| sign-in is federated only | Self sign-up off, the trigger, one web client with no secret, the code flow, refresh as the only explicit flow, 60-minute tokens |
| the topic and the dead-letter queue use the key | Both encrypted with the module's key |
| a second plan changes nothing | Except 5 state machine updates, ignored because LocalStack drops the tracing setting |

Start LocalStack with the paid services and your own auth token, then run the suite:

```bash
LOCALSTACK_AUTH_TOKEN=... localstack start -d
cd test && go test -v -count=1 -timeout 45m ./...
```

Pass the token from your own secret store; never write it into a file in the repository or print
it. LocalStack needs the Docker socket to create Lambda functions; the CI workflow mounts
`/var/run/docker.sock` into the container for that reason. `LOCALSTACK_ENDPOINT` changes the
address (default `http://localhost:4566`) and `TERRAFORM_BINARY=tofu` runs it with OpenTofu. The
suite stops at once when LocalStack answers without Cognito, AppSync or Amplify.

`examples/localstack` passes an existing event data store ARN, because LocalStack 2026.12.0 does not
emulate CloudTrail Lake, and turns deletion protection off so the suite can destroy what it made.

## Pre-commit

```bash
pre-commit install
mise exec terraform@1.17.3 -- pre-commit run --all-files
```

Run it through `mise exec` so the hooks use the pinned Terraform. `.pre-commit-config.yaml` runs
`terraform_fmt`, `terraform_tflint`, `terraform_validate`, `terraform_trivy`, `terraform_checkov` and
`terraform_docs` from pre-commit-terraform v1.108.0, and 13 general hooks from pre-commit-hooks
v6.0.0 (among them JSON and YAML checks, AWS credential and private key detection, and
`no-commit-to-branch`, which refuses a commit on `main`). The hooks skip `appsync/`, `lambda/`,
`stepfunctions/`, `tools/lambda-deps/` and the compile tool's lock file, which stay as generated.
Export `PCT_TFPATH=$(command -v tofu)` to run the Terraform hooks with OpenTofu.

Seven Checkov checks are switched off inline, each with its reason next to it; the README lists them.
`terraform_docs` writes the block between the `BEGIN_TF_DOCS` and `END_TF_DOCS` markers in the
README. Nobody edits that block by hand.

## Following upstream

Everything copied or generated from upstream is refreshed by two scripts:

```bash
git clone --branch <tag> https://github.com/aws-samples/iam-identity-center-team.git upstream
tools/sync-upstream.sh upstream   # Lambda sources, state machines, the compiled API, UPSTREAM
tools/build-lambdas.py            # the zips in lambda/dist; --lock refreshes the dependency pins
tools/build-lambdas.py --check    # what CI runs: the zips match the sources and the pins
terraform init -backend=false && terraform test
```

The compile tool runs `@aws-amplify/graphql-transformer` 2.5.3 with core 3.6.2 and `aws-cdk-lib`
2.279.0. The transformer gives upstream's own slot templates the file names of generated ones, so
they are stored under `templates/upstream/`; any other name collision stops the compile. The compile
also keeps the filter type name `ModelrequestsFilterInput` that upstream's web app declares, and it
stops unless every operation the web app sends validates against the compiled schema. The
`overrides` in `package.json` put the whole tree on that `aws-cdk-lib` release, including the copy
that `graphql-ttl-transformer` pulls in through `@aws-amplify/amplify-cli-core`, and lift
`basic-ftp`, `glob`, `tmp` and `zod` past their advisories; a compile without them writes the same
files. After any change to these pins, run `tools/sync-upstream.sh` and confirm that `git diff`
shows no change to `appsync/`. A new transformer release changes the API: compare every pipeline with
the previous output before taking it; see
[`lessons-learned.md`](lessons-learned.md#2-find-the-mechanism-before-pinning-a-version).

After a sync, compare upstream's `amplify/backend/function/*/*-cloudformation-template.json` with
`lambda.tf` for new functions, environment variables and permissions, and `amplify/backend/custom`
with the matching `.tf` files. The scripts do not do that.

## Continuous integration

Two workflows run on every pull request to `main` and every push to `main`. Neither has credentials
for an AWS account. Actions and shared workflows are pinned to full commit SHAs with the release in
a comment; Dependabot proposes updates weekly for Terraform, Go modules and GitHub Actions, and a
Renovate configuration is also present.

| Workflow | Job | What it does |
|---|---|---|
| `pipeline.yml` | Format check | `terraform fmt -check -recursive -diff` |
| `pipeline.yml` | `<tool> · validate · <dir>` (6 jobs) | `init -backend=false -upgrade` and `validate` in the root, the submodule and `examples/basic`, with each tool |
| `pipeline.yml` | `<tool> · test (mocked provider)` (2 jobs) | The mocked tests with each tool |
| `pipeline.yml` | Vendored files match upstream | Checks out upstream at the commit in `UPSTREAM`, runs `tools/sync-upstream.sh`, fails on any `git diff` in `lambda/src`, `stepfunctions`, `appsync` and `UPSTREAM`, then runs `tools/build-lambdas.py --check` |
| `pipeline.yml` | `<tool> · apply to LocalStack` (2 jobs) | The Terratest suite, with each tool |
| `pipeline.yml` | Release | On a pull request, `Release / Check the version` says what the merge releases; on `main`, see [Release on merge](#release-on-merge) |
| `markdown-lint.yml` | Markdown / markdownlint | Every Markdown file, with the shared rules of github-reusable-workflows v1.17.0 |

The LocalStack jobs read the auth token from the secret `LOCALSTACK_TOKEN`, and give it only to the
step that checks for it and the step that starts LocalStack. The secret is stored twice, as an
Actions secret and as a Dependabot secret, because a Dependabot pull request gets only Dependabot
secrets; since 18 December 2026 Dependabot's pull requests run the suite like any other. A pull
request from a fork gets no secrets; there the jobs post a notice and pass without running.
Anywhere else a missing token fails the jobs, because on `main` the release waits for them. The
test step can reach the Docker daemon, so code in an updated test dependency could read the token
from the LocalStack container. The token opens the LocalStack account, not an AWS account. The
LocalStack image is pinned by digest. Until 20 December 2026 these jobs ran in a workflow of their
own, `localstack.yml`, and a release didn't wait for them.

**The first CI run** was on pull request #1, on 18 December 2026, at commit `45d355c`. Every check
passed: 14 passed and the push-only `Release` job was skipped. The vendored-files job reproduced
the API artifacts with no difference and reported "21 zips match their sources and locks" on a
Linux runner with Node.js 22 and Python 3.13. The Terratest suite applied 316 resources and
destroyed them with each tool.

## Release on merge

The merge of a pull request to `main` is the release. Nobody pushes a tag by hand, and nobody starts
a release by hand.

1. A pull request that changes what ships gets the check `Release / Check the version`, from the
   shared `version-tag.yml` workflow. What ships is listed in `release-paths` in `pipeline.yml`: the
   module's `.tf` files, `appsync/`, `lambda/`, `stepfunctions/`, `modules/`, `examples/`, `tools/`,
   `test/`, `README.md`, `LICENSE`, `NOTICE`, `UPSTREAM` and `release.yml`. The registry shows the
   README, so a change to it is released too.
2. The version comes from the newest tag: the next minor version, or the next major one when a
   merged pull request carries the label `breaking`. A new upstream release that changes inputs,
   outputs or resource names gets that label.
3. On the merge, once the format check, validation, the mocked tests, the vendored-files check and
   both LocalStack applies pass on `main`, the `Release` job tags the version and starts
   `release.yml` on the tag, which publishes the GitHub release with notes listing the pull requests
   merged since the previous tag. The release carries no files. The Terraform Registry reads the tag
   through the repository webhook. If a LocalStack apply fails on `main`, nothing is released until
   a re-run of the failed jobs passes.
4. A release that fails turns the run on `main` red.

**The first release is v0.1.0,** while the module is unproven in a real AWS account. Both Release
jobs in `pipeline.yml` pass `first-version: "0.1.0"` to the shared workflow, which tags that
version when there is no tag yet and ignores the input once one exists. Later merges release
0.2.0, 0.3.0 and so on, and a pull request with the label `breaking` releases 1.0.0, which is
meant to follow a successful test in a real account.

## What does not belong here

- **Changes to upstream's code.** A change to `lambda/src`, `stepfunctions` or `appsync` belongs
  upstream. The next sync would overwrite it, and the vendored-files job fails on it.
- **A zip that does not come from its source.** Rebuild with `tools/build-lambdas.py`; never edit a
  zip.
- **State, plans and variable files.** `.gitignore` leaves out `*.tfstate`, `*.tfvars`,
  `frontend.json` and the Terratest plan file.

## Before you open a pull request

- [ ] `terraform fmt -check -recursive` is clean.
- [ ] Validate passes in the root, `modules/delegated-admin` and `examples/basic`.
- [ ] The mocked tests pass with Terraform and with OpenTofu.
- [ ] `mise exec terraform@1.17.3 -- pre-commit run --all-files` passes.
- [ ] If you touched anything vendored, you ran the sync and the build, and `tools/build-lambdas.py
  --check` passes.
- [ ] A change that alters inputs, outputs or resource names asks for the `breaking` label.
- [ ] Workflow changes keep every action pinned to a full SHA with the release in a comment.
- [ ] The README and these docs still match what the module does.
- [ ] You followed the [contributing
  guide](https://github.com/agusgonzaleznic/.github/blob/main/CONTRIBUTING.md).
- [ ] A report from a real apply says which account setup and Region it used, without account IDs.
