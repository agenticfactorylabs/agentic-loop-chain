#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/router/choose-implement-lane/choose-implement-lane.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Choose the implement lane for an issue: the lane it already holds, else the least loaded one, a
# lane's load being the runs that hold or wait on it; ties go to the first from `issue % LANES`
# onwards (incident I-71, 08/12/2026). Lanes were `issue % LANES` alone, so on the Manager #725
# queued behind #723 and #726 behind #724 while the third lane and four runners sat idle. Then the
# lowest free lane won every tie, so a burst of dispatches in the same minutes all saw lane 1 free
# and all took it: nine queued there one behind another for two and a half hours while lanes 0 and 2
# served newer work (incident I-97, Manager #897, 09/12/2026). A concurrency group cannot say "at
# most N", so N groups stand in for it; this spreads work across them.
#
# Which lanes are busy is read from the router's own active runs: the implement caller job is named
# `call-implement (lane K)`, and a run's title carries its issue as `(#N)` (constitution VI). Two
# issues classified in the same instant can pick the same free lane; the second then queues behind
# the first, which is what every issue did before.
#
# Environment: ISSUE, LANES, REPO, RUN_ID (this run, never counted), GH_TOKEN (actions: read).
# Output: lane=K to GITHUB_OUTPUT. Never fails the route: any read that fails falls back to `issue % LANES`.
set -uo pipefail

: "${ISSUE:?}" "${LANES:?}" "${REPO:?}"
out="${GITHUB_OUTPUT:-/dev/stdout}"
fallback=$(( ISSUE % LANES ))
choose() { echo "lane=$1" >>"$out"; echo "choose-implement-lane: #${ISSUE} -> lane $1 ($2)"; exit 0; }
[ "$LANES" -gt 1 ] || choose 0 "one lane"

runs=""
for status in in_progress queued waiting pending; do
  page="$(gh api "repos/${REPO}/actions/workflows/work-router.yml/runs?status=${status}&per_page=100" \
    --jq '.workflow_runs[] | "\(.id) \(.display_title)"' 2>/dev/null)" || choose "$fallback" "runs unreadable"
  runs+="${page}"$'\n'
done

declare -A load=()
while IFS= read -r line; do
  id="${line%% *}"
  title="${line#* }"
  if [ -z "$id" ] || [ "$id" = "${RUN_ID:-}" ]; then continue; fi
  lanes="$(gh api "repos/${REPO}/actions/runs/${id}/jobs?per_page=100" \
    --jq '.jobs[] | select(.status != "completed") | .name | capture("^call-implement \\(lane (?<k>[0-9]+)\\)").k' 2>/dev/null | tr -d '\r' | sort -u)" \
    || choose "$fallback" "jobs unreadable"
  for k in $lanes; do
    # A dispatched run is titled `Working (Implement): #N`, a labelled one `...: <title> (#N)`; the
    # first form never matched, so a second run for an issue took a free lane (incident I-81).
    case "$title" in *"(#${ISSUE})" | *": #${ISSUE}") choose "$k" "this issue already holds it" ;; esac
    load["$k"]=$(( ${load[$k]:-0} + 1 ))
  done
done <<<"$runs"

least=""
for ((k = 0; k < LANES; k++)); do
  if [ -z "$least" ] || [ "${load[$k]:-0}" -lt "$least" ]; then least="${load[$k]:-0}"; fi
done
for ((i = 0; i < LANES; i++)); do
  k=$(( (fallback + i) % LANES ))
  if [ "${load[$k]:-0}" -eq "$least" ]; then
    if [ "$least" -eq 0 ]; then choose "$k" "free"; fi
    choose "$k" "every lane busy; queued where ${least} run(s) hold or wait"
  fi
done
