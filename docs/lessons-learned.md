# Lessons learned

A retrospective on building **terraform-aws-iam-identity-center-team**, from the first commit on
17 December 2026 to the first CI run on pull request #1 on 18 December 2026, before any release.

**What was built:** a Terraform and OpenTofu module that creates TEAM's backend as native resources
(316 of them in the LocalStack example), a submodule for the management account, a tool that
compiles upstream's Amplify GraphQL schema offline into 336 templates and a manifest, a reproducible
build for 21 Lambda zips, 4 mocked test runs, a Terratest suite with 11 subtests on LocalStack, and
three CI workflows. It has never been applied to a real AWS account.

**How:** six commits on one branch, an independent security review in the middle whose verdict was
"do not publish as is", a commit of fixes, then the LocalStack suite. The [security
audit](security.md) and the [design review](design-review.md) record the findings; this page records
what they taught.

## 1. Generated infrastructure has to be generated where you can read it

Upstream's backend is not in its repository: the Amplify CLI writes the resolvers while it deploys.
Moving it to Terraform meant running that generation offline and committing the result, then
proving in CI that the committed result is what the generation gives. Without that last step, the
336 templates and 21 zips would be a large unreviewable blob, which is exactly what the module set
out to remove. The "Vendored files match upstream" job is what makes the copy trustworthy, and on
its first run it found no difference.

## 2. Find the mechanism before pinning a version

The first build compiled the schema with `@aws-amplify/graphql-transformer` 2.5.3. The output looked
complete and passed every structural check. The security review found upstream's `createRequests`
validation at the head of the pipelines of `createEligibility`, `createApprovers`, `createSettings`
and `createSessions`, which would have rejected them. I pinned 1.8.7, the release the Amplify CLI
runs, and the symptom went away.

The cause was in my own compile tool. 2.5.3 shares one defaults function between the create
mutations and names its template after the first of them, `Mutation.createRequests.init.1.req.vtl`,
which is also the name of upstream's check. `compile.js` stored templates by file name, so the later
one replaced the earlier. The pin hid that bug, and it held the tool on an `aws-cdk-lib` release
whose bundled packages carry open advisories, because 1.8.7 compiles with nothing newer.

The lesson: when a newer library changes your output, find the line that changes before you pin the
old version. A pin that makes a symptom go away says nothing about its cause. Make silent overwrites
in your own glue code an error: with the collision check added at the time, the 2.5.3 compile stops
on that name. A version change still changes the API, so the diff of every pipeline against the
previous output is part of it; [`design-review.md`](design-review.md#compile-the-schema-offline)
lists the result for 1.8.7 to 2.5.3.

## 3. Facts that are easy to get wrong

These cost time once, and each is now in a comment, a test or a doc:

- **Admin roles are execution role names.** The generated resolvers compare the caller's assumed
  role, so the list must hold `<name>-<Short>-lambda`, not function names. A mocked test and the
  Terratest suite check it.
- **Upstream's feature flags matter.** `useSubUsernameForDefaultIdentityClaim: true` and
  `secondaryKeyAsGSI: true` change what the transformer generates.
- **VTL and `templatefile` do not mix.** Placeholders and a `replace()` chain avoid the clash; a test
  fails on any placeholder left over.
- **A dependency cycle hides in one `for_each`.** The user pool needs the pre token generation
  function, the other functions need the API, the API needs the user pool. That one function is
  declared on its own.
- **The floor follows the tests.** `mock_provider` needs Terraform 1.7 and OpenTofu 1.8, so 1.8 is
  the lowest version both tools can test. The first commit had required 1.17 without need.
- **Pre-commit uses whatever Terraform is on the path.** Run it with
  `mise exec terraform@1.17.3 -- pre-commit run --all-files`.
- **Switching tools needs a fresh `init`.** After moving between `terraform` and `tofu` in one
  folder, `test` needs `init` again.
- **Upstream ships a resolver for a function it does not ship.** `Query.updateRequestData` points
  at `teamupdateRequest`, which is not in upstream's repository. The module leaves it out and a test
  checks that it is the only one.
- **Release paths are a list of names.** The shared release workflow releases only when a merged
  file is in `release-paths`, and `kms.tf` was in neither list in `pipeline.yml`, so a change to
  the key alone would have released nothing. A new root file goes into both lists.

## 4. An emulator proves the wiring, not the permissions

LocalStack applied all 316 resources and destroyed them, with both tools. That proves every request
the module makes is accepted by something that answers like AWS. Its limits, all found by running
it (LocalStack 2026.12.0):

- It needs the Docker socket to create a Lambda function. Without it the apply fails with "Docker
  not available". The workflow mounts `/var/run/docker.sock`; this was found by running the suite
  the way the workflow does, before CI ever ran.
- It does not emulate CloudTrail Lake, so the example passes an existing store's ARN and the event
  data store is never created.
- It does not store a state machine's tracing setting, so a second plan shows 5 updates. The suite
  ignores exactly those.
- It accepts a Cognito sign-up that AWS would refuse, so only the setting can be asserted.
- As CI runs it, it does not enforce IAM or key policies. A permission that is wrong, too wide or too narrow, shows
  only in a real account.
- Cognito, AppSync and Amplify are in the paid image only, so the suite needs an auth token and a
  repository secret, and skips itself on forks.

The lesson: write down what the emulator cannot see, next to the test, so a green run is not read as
more than it is. The README's "What none of this proves" and the test comments do that.

## 5. Scanners pass what they cannot parse

Run locally through pre-commit, Trivy and Checkov both reported zero findings after `be6547b`, with seven Checkov checks switched off
inline. Neither reported the wildcard IAM statements kept from upstream, because `lambda.tf` and
`stepfunctions.tf` build those statements from lists. A clean scan said nothing about them. The
security review then found twelve things the scanners had not, among them role trust, IAM scope, a
token in function events and the transformer version. Scanners are a floor.

## 6. Review before the first pull request, not after

The review ran on the third commit, before any pull request and before CI had ever run. Its
verdict, "do not publish as is", cost one commit to
answer. One item was left open on purpose (a user changing their own e-mail attribute), because the
fix could break the web app and the attack could not be confirmed without a live user pool. Leaving
it open, with its reason in the docs, is better than a fix nobody can test.

## 7. What the first CI run showed

Pull request #1 was the first time any workflow ran. On 18 December 2026 every check passed at the
first attempt: format, six validate jobs, two mocked test jobs, the vendored-files job, the version
check, Markdown lint and both LocalStack jobs (about 8 and 7 minutes). Two things it settled that
could not be settled locally:

- **The zips reproduce on Linux.** The vendored-files job rebuilt all 21 zips on an Ubuntu runner
  with Node.js 22 and Python 3.13 and found their contents equal to the committed ones. The build
  had not been checked on Linux before.
- **The version check reported "The merge releases v1.0.0".** With no tag yet, the shared workflow
  would tag 1.0.0, and it had no way to start lower. The intended first release is v0.1.0, while the
  module is unproven in AWS, so the shared workflow gained a `first-version` input (v1.17.0) and
  `pipeline.yml` sets it; the check then reported "The merge releases v0.1.0". Read what a release
  check says before the merge, not after.

## 8. Say what has not been done, first

Every doc in this repository opens with the same fact: the module has never been applied to a real
AWS account. Mocked tests, an emulator and a review are real evidence of different things, and none
of them is a sign-in, a request, an approval or a grant. The two changes most likely to fail in a
real account, the KMS key policy and the IAM limit to Identity Center's role path, are named in the
README so the first person to apply it knows where to look.

## The one-line version

Generate what you deploy where you can read it, pin the generator to the version the original tool
runs, and say plainly which proof each test is and is not.
