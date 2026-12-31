#!/usr/bin/env bash
set -euo pipefail

# Decides whether a community sync can be merged without a person looking at it.
# Exits 0 when it can. Otherwise prints the reasons as a Markdown list and exits 1.
#
# Usage: ./scripts/auto-merge-gate.sh <base-ref> <head-ref>

BASE="$1"
HEAD="$2"
HUB_FILE="skillshare-hub.json"
MAX_REMOVED=5
MAX_UNSCORED=5

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT
git show "$BASE:$HUB_FILE" > "$work_dir/base.json"
git show "$HEAD:$HUB_FILE" > "$work_dir/head.json"

files=$(git diff --name-only "$BASE...$HEAD")
unexpected=$(echo "$files" | grep -vE '^(skills/[^/]+\.json|skillshare-hub\.json|README\.md)$' || true)

reasons=$(jq -rn \
  --slurpfile base "$work_dir/base.json" --slurpfile head "$work_dir/head.json" \
  --argjson max_removed "$MAX_REMOVED" --argjson max_unscored "$MAX_UNSCORED" \
  --arg unexpected "$unexpected" '
  def by_name: map({(.name): .}) | add // {};
  def names: map("`\(.name)`") | join(", ");
  ($base[0].skills | by_name) as $old |
  ($head[0].skills | by_name) as $new |
  [$new[] | select($old[.name] == null)] as $added |
  [$old[] | select($new[.name] == null)] as $removed |
  [$new[] | select($old[.name] != null
    and [.source, .skill] != ($old[.name] | [.source, .skill]))] as $moved |
  [$added[] | select(.riskLabel | IN("clean", "low", "medium") | not)] as $risky |
  [$new[] | select(.riskLabel == null)] as $unscored |
  (if $risky != [] then
    "- New skills not audited as clean, low or medium: \($risky | map("`\(.name)` (\(.riskLabel // "no score"))") | join(", "))" else empty end),
  (if ($removed | length) > $max_removed then
    "- \($removed | length) skills removed (limit \($max_removed)): \($removed | names)" else empty end),
  (if $moved != [] then "- Existing skills with a new source: \($moved | names)" else empty end),
  (if ($unscored | length) > $max_unscored then
    "- \($unscored | length) skills have no audit score (limit \($max_unscored))" else empty end),
  (if $unexpected != "" then
    "- Files a sync should not touch: \($unexpected | split("\n") | map("`\(.)`") | join(", "))" else empty end)
')

if [ -n "$reasons" ]; then
  echo "$reasons"
  exit 1
fi
