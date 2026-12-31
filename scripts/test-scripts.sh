#!/usr/bin/env bash
set -euo pipefail

# Self-check for the source parsing shared by audit.sh and audit-all.sh, for
# build.sh keeping audit scores, and for the auto-merge gate.
#
# Parsing: loads each script's parse_source() without running the script, then checks
# that every source form maps to the expected clone URL and subpath.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

cases=(
  # source|clone_url|subpath
  "owner/repo|https://github.com/owner/repo.git|"
  "owner/repo/my-skill|https://github.com/owner/repo.git|my-skill"
  "https://github.com/owner/repo/tree/main/skills/x|https://github.com/owner/repo.git|skills/x"
  "https://gitlab.com/team/deploy-guard|https://gitlab.com/team/deploy-guard|"
  "git@git.company.com:platform/ai-skills.git//skills/reviewer|git@git.company.com:platform/ai-skills.git|skills/reviewer"
  "git@git.company.com:platform/ai-skills.git|git@git.company.com:platform/ai-skills.git|"
  "ssh://git@git.company.com:2222/platform/ai-skills.git//skills/reviewer|ssh://git@git.company.com:2222/platform/ai-skills.git|skills/reviewer"
  "ssh://git@git.company.com/platform/ai-skills.git|ssh://git@git.company.com/platform/ai-skills.git|"
)

failed=0
for script in audit.sh audit-all.sh; do
  eval "$(sed -n '/^parse_source() {/,/^}/p' "$SCRIPT_DIR/$script")"
  for c in "${cases[@]}"; do
    IFS='|' read -r source want_url want_sub <<< "$c"
    got=$(parse_source "$source")
    want=$(printf '%s\t%s' "$want_url" "$want_sub")
    if [ "$got" != "$want" ]; then
      echo "FAIL: $script parse_source '$source'"
      echo "  want: $want"
      echo "  got:  $got"
      failed=1
    fi
  done
  unset -f parse_source
done

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: parse_source (${#cases[@]} cases × 2 scripts)"

# --- build.sh keeps scores, but only for entries whose source is unchanged ---
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
git init -q .
git config user.name test
git config user.email test@example.com
git config commit.gpgsign false
mkdir skills

cat > skills/a.json <<'JSON'
[{"name":"same","description":"d","source":"o/r/same"},
 {"name":"moved","description":"d","source":"o/new/moved"},
 {"name":"fresh","description":"d","source":"o/r/fresh"}]
JSON
cat > skillshare-hub.json <<'JSON'
{"schemaVersion":1,"skills":[
 {"name":"same","description":"d","source":"o/r/same","riskScore":0,"riskLabel":"clean","auditedAt":"t"},
 {"name":"moved","description":"d","source":"o/old/moved","riskScore":0,"riskLabel":"clean","auditedAt":"t"}]}
JSON
"$SCRIPT_DIR/build.sh" > /dev/null
got=$(jq -c '[.skills[] | [.name, .riskScore, .riskLabel, .auditedAt]]' skillshare-hub.json)
want='[["fresh",null,null,null],["moved",null,null,null],["same",0,"clean","t"]]'
if [ "$got" != "$want" ]; then
  echo "FAIL: build.sh audit scores"
  echo "  want: $want"
  echo "  got:  $got"
  exit 1
fi
rm skillshare-hub.json
"$SCRIPT_DIR/build.sh" > /dev/null
[ "$(jq '.skills | length' skillshare-hub.json)" = 3 ] || { echo "FAIL: build.sh without a previous hub file"; exit 1; }
echo "OK: build.sh keeps audit scores"

# --- auto-merge-gate.sh ---
# Base: 20 scored skills s0..s19. Each case edits the hub JSON with a jq filter.
jq -n '{schemaVersion:1, skills:[range(20) | {name:"s\(.)", description:"d", source:"o/r/s\(.)", riskScore:0, riskLabel:"clean"}]}' > skillshare-hub.json
git add -A && git commit -qm base
git tag base

gate_case() {
  local want="$1" label="$2" filter="$3" extra="${4:-}" got=merge
  git checkout -q --detach base
  jq "$filter" skillshare-hub.json > hub.tmp && mv hub.tmp skillshare-hub.json
  [ -z "$extra" ] || { mkdir -p "$(dirname "$extra")"; echo x > "$extra"; }
  git add -A && git commit -q --allow-empty -m "$label"
  "$SCRIPT_DIR/auto-merge-gate.sh" base HEAD > /dev/null || got=hold
  if [ "$got" != "$want" ]; then
    echo "FAIL: auto-merge gate, $label: want $want, got $got"
    exit 1
  fi
}
new='{name:"new",description:"d",source:"o/r/new"}'
gate_case merge "no list change"      '.'
gate_case merge "medium newcomer"     ".skills += [$new + {riskLabel:\"medium\"}]"
gate_case hold  "high newcomer"       ".skills += [$new + {riskLabel:\"high\"}]"
gate_case hold  "unscored newcomer"   ".skills += [$new]"
gate_case merge "5 removals"          'del(.skills[:5])'
gate_case hold  "6 removals"          'del(.skills[:6])'
gate_case hold  "changed source"      '.skills[0].source = "x/y/s0"'
gate_case merge "5 unscored"          'del(.skills[:5][].riskLabel)'
gate_case hold  "6 unscored"          'del(.skills[:6][].riskLabel)'
gate_case hold  "file outside a sync" '.' scripts/x.sh
echo "OK: auto-merge gate"
