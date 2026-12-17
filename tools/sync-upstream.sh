#!/usr/bin/env bash
# Refreshes everything this module vendors from aws-samples/iam-identity-center-team.
#
#   tools/sync-upstream.sh <path to an upstream checkout>
#
# Vendored:
#   lambda/src/<function>/     Lambda sources, unmodified
#   stepfunctions/*.asl.json   state machine definitions, unmodified
#   appsync/                   compiled GraphQL schema, VTL templates, manifest
#   UPSTREAM                   the upstream commit and tag the copy was taken from
set -euo pipefail

upstream="${1:?usage: tools/sync-upstream.sh <path to an upstream checkout>}"
upstream="$(cd "$upstream" && pwd)"
root="$(cd "$(dirname "$0")/.." && pwd)"

fn_dir="$upstream/amplify/backend/function"
sfn_tpl="$upstream/amplify/backend/custom/stepfunctions/stepfunctions-cloudformation-template.json"

echo "==> Lambda sources"
rm -rf "$root/lambda/src"
mkdir -p "$root/lambda/src"
for dir in "$fn_dir"/*/; do
  name="$(basename "$dir")"
  mkdir -p "$root/lambda/src/$name"
  for f in index.py index.js package.json; do
    [ -f "$dir/src/$f" ] && cp "$dir/src/$f" "$root/lambda/src/$name/$f"
  done
done

echo "==> Step Functions definitions"
rm -rf "$root/stepfunctions"
mkdir -p "$root/stepfunctions"
for sm in Grant Revoke Reject Schedule Approval; do
  jq -S ".Resources.${sm}StateMachine.Properties.Definition" "$sfn_tpl" \
    > "$root/stepfunctions/$(echo "$sm" | tr '[:upper:]' '[:lower:]').asl.json"
done
if grep -l -E '"(Ref|Fn::[A-Za-z]+)"' "$root"/stepfunctions/*.asl.json; then
  echo "a state machine definition contains CloudFormation intrinsics; handle them before using it" >&2
  exit 1
fi

echo "==> AppSync schema, templates and manifest"
(cd "$root/tools/appsync-compile" && npm ci --no-audit --no-fund --ignore-scripts >/dev/null && node compile.js "$upstream" "$root/appsync" 2>/dev/null)

echo "==> UPSTREAM"
{
  echo "repository: https://github.com/aws-samples/iam-identity-center-team"
  echo "commit: $(git -C "$upstream" rev-parse HEAD)"
  echo "tag: $(git -C "$upstream" describe --tags --exact-match 2>/dev/null || echo none)"
} > "$root/UPSTREAM"
cat "$root/UPSTREAM"
