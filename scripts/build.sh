#!/usr/bin/env bash
set -euo pipefail

SKILLS_DIR="${1:-skills}"
HUB_FILE="skillshare-hub.json"

if [ ! -d "$SKILLS_DIR" ]; then
  echo "ERROR: $SKILLS_DIR directory not found"
  exit 1
fi

# Count source files
files=("$SKILLS_DIR"/*.json)
if [ ${#files[@]} -eq 0 ]; then
  echo "ERROR: No .json files found in $SKILLS_DIR"
  exit 1
fi

# Audit scores live only in the hub file (audit-all.sh writes them), so carry
# them over for entries that still point at the same skill.
previous=$(mktemp)
trap 'rm -f "$previous"' EXIT
if [ -s "$HUB_FILE" ]; then
  cp "$HUB_FILE" "$previous"
else
  echo '{"skills":[]}' > "$previous"
fi

# Merge all arrays, sort by name, wrap in hub schema
jq -s --slurpfile previous "$previous" '
  def key: [.name, .source, (.skill // "")] | tojson;
  ($previous[0].skills
    | map({(key): ({riskScore, riskLabel, auditedAt} | with_entries(select(.value != null)))})
    | add // {}) as $scores |
  {
    schemaVersion: 1,
    skills: ([.[][]] | sort_by(.name) | map(. + ($scores[key] // {})))
  }' "${files[@]}" > "$HUB_FILE"

count=$(jq '.skills | length' "$HUB_FILE")
echo "Built: $HUB_FILE ($count skills from ${#files[@]} files)"
