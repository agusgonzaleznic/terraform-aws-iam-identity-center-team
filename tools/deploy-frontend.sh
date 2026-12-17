#!/usr/bin/env bash
# Builds the upstream React app against a deployed module and publishes it to
# the module's Amplify Hosting branch.
#
#   terraform output -json frontend > frontend.json     # the module's "frontend" output
#   tools/deploy-frontend.sh <upstream checkout> frontend.json
#   tools/deploy-frontend.sh --build-only <upstream checkout> frontend.json
#
# The upstream checkout must be at the commit recorded in UPSTREAM, so the app
# matches the API this module deploys. It is copied before building and left
# untouched. Needs: node, npm, jq, zip, curl and, unless --build-only, the AWS
# CLI with credentials for the TEAM account.
#
# The build runs upstream's code and its dependencies. To keep that away from
# credentials for the account that administers Identity Center, build with
# --build-only in a shell without them, or give the publishing step a role that
# can only call amplify:CreateDeployment and amplify:StartDeployment on this app.
set -euo pipefail

build_only=false
if [ "${1:-}" = "--build-only" ]; then
  build_only=true
  shift
fi
upstream="${1:?usage: tools/deploy-frontend.sh [--build-only] <upstream checkout> <frontend.json>}"
config="${2:?usage: tools/deploy-frontend.sh [--build-only] <upstream checkout> <frontend.json>}"

root="$(cd "$(dirname "$0")/.." && pwd)"
expected="$(sed -n 's/^commit: //p' "$root/UPSTREAM")"
actual="$(git -C "$upstream" rev-parse HEAD)"
if [ "$expected" != "$actual" ]; then
  echo "upstream checkout is at $actual, this module was generated from $expected" >&2
  exit 1
fi

app_id="$(jq -er '.amplify_app_id' "$config")"
branch="$(jq -er '.amplify_branch' "$config")"
region="$(jq -er '.region' "$config")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "==> Copying the app"
git -C "$upstream" archive --format=tar HEAD -- src public package.json package-lock.json | tar -x -C "$work"

echo "==> Writing src/aws-exports.js and src/parameters.json"
{
  echo "const awsmobile = $(jq '.aws_exports' "$config");"
  echo "export default awsmobile;"
} > "$work/src/aws-exports.js"
jq '.parameters' "$config" > "$work/src/parameters.json"

echo "==> Building"
# No install scripts: the app has hundreds of dependencies, and this shell may hold credentials.
(cd "$work" && npm ci --ignore-scripts --no-audit --no-fund >/dev/null && npm run build >/dev/null)
(cd "$work/build" && zip -q -r "$work/build.zip" .)
echo "    $(du -h "$work/build.zip" | cut -f1) zipped"

if $build_only; then
  echo "==> Build only, nothing published"
  exit 0
fi

echo "==> Publishing to Amplify app $app_id, branch $branch"
deployment="$(aws amplify create-deployment --region "$region" --app-id "$app_id" --branch-name "$branch" --output json)"
job_id="$(jq -er '.jobId' <<<"$deployment")"
curl --fail --silent --show-error --upload-file "$work/build.zip" "$(jq -er '.zipUploadUrl' <<<"$deployment")"
aws amplify start-deployment --region "$region" --app-id "$app_id" --branch-name "$branch" --job-id "$job_id" --output json \
  | jq -r '"    job \(.jobSummary.jobId): \(.jobSummary.status)"'
