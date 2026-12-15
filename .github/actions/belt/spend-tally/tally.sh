#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/belt/spend-tally/tally.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The week's spend per route (feature 015 FR-009, FR-011, contracts/prices-and-budgets.md),
# counted by the belt and kept on the loop's state issue as the `spend-tally` block:
#
#   <!-- spend-tally: week=2026-W50 since=5123456789 -->
#   <!-- spend-tally: route=audit runs=3 unpriced=0 credits=86.07 USD=0.860687 -->
#
# Each pass lists the repository's artefacts newest first and takes the agent usage artefacts
# (`<prefix>-usage`) above `since`, the highest artefact id already counted: one download each,
# never one twice. Each is priced by price-run.sh and added to its route, the worker the run's
# aw_info.json names. A run that started in an earlier ISO week (UTC) is passed over, and a new
# week starts the totals again. A run whose artefact is gone, or which has no price, is counted
# as unpriced, never as 0. Runs that finish between two belts are counted by the next one, so a
# budget can be overrun by up to one belt interval of runs (the documents say so).
#
# Environment: REPO, GH_TOKEN (the App's: it writes the state issue), BOT_LOGIN; PRICES_JSON,
# BUDGETS_JSON (the routes with a weekly budget, for the log); TALLY_NOW, the time to count the
# week from (tests); TALLY_MAX_PAGES, the most artefact pages one pass reads (3).
set -euo pipefail
here="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "${here}/../../lib/markers/markers.sh"

: "${REPO:?REPO is required}" "${BOT_LOGIN:?BOT_LOGIN is required}"
max_pages="${TALLY_MAX_PAGES:-3}"
now="${TALLY_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
week="$(date -u -d "$now" +%G-W%V)"

record() {
  OUTCOME="$1" ROUTE=spend-tally SUBJECT="-" REASON="$2" DETAIL="$3" \
    bash "${here}/../../outcome/record-outcome/record-outcome.sh" ||
    echo "::warning::spend-tally: could not record the outcome ($2)."
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

STATE_FILE="${work}/state.md" GITHUB_OUTPUT="${work}/read.out" bash "${here}/../../lib/loop-state/read-state.sh"
previous="$(marker_values spend-tally <"${work}/state.md")"

# The block as it stands: the week and cursor on the first line, a line per route after it.
field() { sed -n "s/^\(.* \)\{0,1\}$1=\([^ ]*\).*/\2/p" | awk 'NR == 1'; }
old_week="$(grep '^week=' <<<"$previous" | field week || true)"
since="$(grep '^week=' <<<"$previous" | field since || true)"
case "$since" in '' | *[!0-9]*) since=0 ;; esac
totals='{}'
if [ "$old_week" = "$week" ]; then
  # route=R key=value ... -> {"R": {"key": value}}, every figure a number.
  totals="$(grep '^route=' <<<"$previous" | jq -Rn '
    reduce (inputs | split(" ") | map(capture("^(?<key>[^=]+)=(?<value>.*)$")) | from_entries) as $line
      ({}; .[$line.route] = ($line | del(.route) | with_entries(.value |= (tonumber? // 0))))' || echo '{}')"
elif [ -n "$old_week" ]; then
  echo "spend-tally: a new week, ${week}; the totals of ${old_week} start again."
fi

# The usage artefacts above the cursor, oldest first. The list is newest first, so a page whose
# last artefact is at or below the cursor is the last one needed.
: >"${work}/artifacts.jsonl"
page=1
top=0
reached=false
while [ "$page" -le "$max_pages" ]; do
  if ! listed="$(gh api "repos/${REPO}/actions/artifacts?per_page=100&page=${page}" --jq '[.artifacts[] | {id, name, expired, created_at}]')"; then
    echo "::error::spend-tally: the artefacts of ${REPO} could not be listed, so the week's spend is unknown." >&2
    record failed invalid-input "The artefact list could not be read; the tally is unchanged."
    exit 1
  fi
  jq -c --argjson since "$since" '.[] | select(.id > $since and (.name | test("(^|-)usage$")))' <<<"$listed" >>"${work}/artifacts.jsonl"
  count="$(jq 'length' <<<"$listed")"
  lowest="$(jq '[.[].id] | min // 0' <<<"$listed")"
  highest="$(jq '[.[].id] | max // 0' <<<"$listed")"
  [ "$highest" -le "$top" ] || top="$highest"
  if [ "$count" -lt 100 ] || [ "$lowest" -le "$since" ]; then
    reached=true
    break
  fi
  page=$((page + 1))
done
# Everything listed has been considered, so the cursor moves to the newest artefact even when no
# usage artefact was among them. Past the page cap, older runs are not counted, and it says so.
if [ "$reached" != "true" ]; then
  echo "::warning::spend-tally: more than ${max_pages} pages of artefacts since the last pass; the older runs among them are not counted."
fi

new_since="$since"
runs=0
while IFS= read -r artifact; do
  [ -n "$artifact" ] || continue
  id="$(jq -r '.id' <<<"$artifact")"
  [ "$id" -gt "$new_since" ] && new_since="$id"
  dir="${work}/${id}"
  mkdir -p "$dir"
  route="unknown"
  priced='{"cost":null,"currency":null,"credits":null,"reason":"no-usage"}'
  if [ "$(jq -r '.expired' <<<"$artifact")" != "true" ] &&
    gh api "repos/${REPO}/actions/artifacts/${id}/zip" >"${dir}/usage.zip" &&
    unzip -o -q "${dir}/usage.zip" -d "$dir" >/dev/null 2>&1; then
    usage_file="$(find "$dir" -name agent_usage.json -print -quit)"
    info_file="$(find "$dir" -name aw_info.json -print -quit)"
    if [ -n "$info_file" ]; then
      # .github/workflows/agent-merge-gate.lock.yml@refs/heads/main -> merge-gate
      route="$(jq -r '.workflow_id // "" | sub("@.*$"; "") | split("/") | last | sub("^agent-"; "") | sub("\\.lock\\.yml$"; "") | if . == "" then "unknown" else . end' "$info_file")"
      started="$(jq -r '.created_at // ""' "$info_file")"
      if [ -n "$started" ] && [ "$(date -u -d "$started" +%G-W%V)" != "$week" ]; then
        echo "spend-tally: artefact ${id} (${route}) started in an earlier week; not counted."
        continue
      fi
    fi
    priced="$(RUN_STARTED_AT="$(jq -r '.created_at' <<<"$artifact")" bash "${here}/price-run.sh" "${usage_file:-${dir}/none}" "${info_file:-}")"
  else
    echo "::warning::spend-tally: the usage artefact ${id} could not be read (expired or gone); it is counted as unpriced."
  fi
  runs=$((runs + 1))
  totals="$(jq -c --arg route "$route" --argjson run "$priced" '
    .[$route] as $was
    | .[$route] = (($was // {runs: 0, unpriced: 0, credits: 0})
      | .runs += 1
      | .credits += ($run.credits // 0)
      | if $run.cost == null then .unpriced += 1 else .[$run.currency] = ((.[$run.currency] // 0) + $run.cost) end)' <<<"$totals")"
  echo "spend-tally: artefact ${id}: ${route}, $(jq -r 'if .cost == null then "unpriced (" + .reason + ")" else "\(.cost) \(.currency)" end' <<<"$priced")."
done < <(jq -sc 'sort_by(.id) | .[]' "${work}/artifacts.jsonl")
[ "$top" -le "$new_since" ] || new_since="$top"

values="$(
  echo "week=${week} since=${new_since}"
  jq -r 'to_entries | sort_by(.key)[] | .key as $route | .value
    | "route=\($route) runs=\(.runs) unpriced=\(.unpriced) credits=\(.credits * 100 | round / 100)"
      + ([to_entries[] | select(.key | test("^[A-Z]{3}$")) | " \(.key)=\(.value * 1000000 | round / 1000000)"] | sort | add // "")' <<<"$totals"
)"

STATE_FILE="${work}/write-state.md" GITHUB_OUTPUT="${work}/write.out" BLOCK=spend-tally VALUES="$values" bash "${here}/../../lib/loop-state/write-state.sh"
written="$(sed -n 's/^written=//p' "${work}/write.out")"
issue="$(sed -n 's/^issue=//p' "${work}/write.out")"
budgets="${BUDGETS_JSON:-}"
[ -n "$budgets" ] || budgets='{}'
budgeted="$(jq -r 'keys | join(",")' <<<"$budgets" 2>/dev/null || true)"
echo "spend-tally: ${runs} new run(s); week ${week}; budgets on ${budgeted:-no route}."
if [ "$written" = "true" ]; then
  record acted acted "Counted ${runs} new run(s) into the ${week} spend tally on #${issue}."
else
  record no-action nothing-changed "The ${week} spend tally on #${issue:-?} is unchanged; no new runs."
fi
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "week=${week}"
    echo "runs=${runs}"
    echo "issue=${issue}"
  } >>"$GITHUB_OUTPUT"
fi
