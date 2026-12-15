#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/gate/merge-gate/write-finding-markers.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# One `gate-finding` marker per check the gate's assessment flagged (feature 016 FR-022,
# contracts/learned-rules.md), so the learn-rules pass can count findings of one kind about one
# area without reading the agent's prose. Posted with the App token, so the pass counts only
# markers the App wrote and a person cannot add one by hand.
#
#   <!-- gate-finding: check=<1..10> severity=<blocker|major|minor|flag> area=<dir|.|-> pr=<n> -->
#
# severity: under review mode, the highest rank among the `- [rank]` findings that name the check
# (`Check <n>` or its name); `flag` otherwise. area: the directory of the first `file:line` the
# row names, or failing that the first such finding names, cut to two segments; `-` when none.
#
# Environment: GH_TOKEN, REPO, PR, COMMENT_TARGET, OUTPUT_FILE, GATE_MODE (fix|review), ADVISE
# (true for shadow advice on a person's pull request, which writes nothing).
# Output: count (markers written).

set -euo pipefail
: "${REPO:?write-finding-markers: REPO is required}"
: "${PR:?write-finding-markers: PR is required}"
out="${GITHUB_OUTPUT:-/dev/stdout}"
target="${COMMENT_TARGET:-$PR}"

if [ "${ADVISE:-false}" = true ] || [ -z "${OUTPUT_FILE:-}" ] || [ ! -f "$OUTPUT_FILE" ]; then
  echo "count=0" >> "$out"
  exit 0
fi

body="$(jq -r --arg target "$target" --arg pr "$PR" '
  [.items[]? | select(.type == "add_comment" and (.body | type == "string"))
    | select((.item_number | tostring) as $n | $n == $target or $n == $pr)] | .[0].body // ""' "$OUTPUT_FILE" | tr -d '\r')"

names=("" "CI Status" "Auth & Security" "API & Contracts" "Tests" "CI/CD & Workflow" "Protected files" "Scope" "Risk indicators" "Mergeability" "Confidence")

# The directory of the first `path:line` in the text, cut to two segments.
area_of() {
  local file dir
  file="$(printf '%s\n' "$1" | grep -oE '[A-Za-z0-9_.@/-]+\.[A-Za-z0-9]+:[0-9]+' | sed -n 1p | sed 's/:[0-9]*$//' || true)"
  [ -n "$file" ] || return 1
  file="${file#./}"
  case "$file" in
    */*) dir="${file%/*}"; printf '%s\n' "$dir" | cut -d/ -f1-2 ;;
    *) echo "." ;;
  esac
}

markers=""
count=0
for n in 1 2 3 4 5 6 7 8 9 10; do
  row="$(printf '%s\n' "$body" | grep -E "^[[:space:]]*\|?[[:space:]]*${n}[[:space:]]*(\||$(printf '\t'))" | sed -n 1p || true)"
  status="$(printf '%s' "$row" | grep -oE '✅|⚠|❌' | sed -n 1p || true)"
  case "$status" in ⚠ | ❌) ;; *) continue ;; esac

  # The findings that name this check, by number or by name.
  ranked="$(printf '%s\n' "$body" | grep -iE "^[[:space:]]*[-*][[:space:]]+\[(blocker|major|minor)\]" || true)"
  findings="$( { printf '%s\n' "$ranked" | grep -iE "check ${n}([^0-9]|\$)" || true
    printf '%s\n' "$ranked" | grep -iF -e "${names[$n]}" || true; } | awk 'NF && !seen[$0]++')"
  severity=flag
  if [ "${GATE_MODE:-fix}" = review ] && [ -n "$findings" ]; then
    for rank in blocker major minor; do
      if printf '%s\n' "$findings" | grep -iE "\[${rank}\]" >/dev/null; then severity="$rank"; break; fi
    done
  fi
  area="$(area_of "$row" || area_of "$findings" || echo "-")"
  markers+="<!-- gate-finding: check=${n} severity=${severity} area=${area} pr=${PR} -->"$'\n'
  count=$((count + 1))
done

if [ "$count" -gt 0 ]; then
  comment="$(printf '%s' "$markers")"$'\n'"_The merge gate's ${count} finding(s) on #${PR}, recorded for the repeated-findings pass._"
  gh api "repos/${REPO}/issues/${target}/comments" -f body="$comment" >/dev/null
fi
echo "count=${count}" >> "$out"
