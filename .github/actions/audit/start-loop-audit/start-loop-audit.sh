#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/audit/start-loop-audit/start-loop-audit.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Start the loop-health audit from the belt when the collector's facts warrant it (feature 015
# FR-020, FR-021, FR-027, contracts/loop-health.md "Trigger"). The collector
# (audit/collect-loop-health) has already run and said whether anything warrants an agent; this
# keeps what it saw on the state issue and applies the debounce:
#
#   1. the facts are complete (FR-027)                    else loop-health-incomplete
#   2. the collector's trigger holds (FR-020)             else loop-audit-not-warranted
#   3. no loop-audit run is queued or running             else loop-audit-cooling
#   4. loop-audit-last is older than COOLDOWN_HOURS       else loop-audit-cooling
#   5. fewer than MAX_OPEN_REPORTS open HEALTH_LABEL issues else loop-audit-backpressure
#   6. the week's loop-audit budget is not spent           else budget-spent
#
# then dispatches the route and writes `<!-- loop-audit-last: <time> -->` to the state issue, so
# a doubled or late belt cannot start a second one.
#
# The budget is the router's own check (router/check-budget, feature 015 FR-011): the spend tally
# the belt keeps on the state issue against `budgets.weekly.loop-audit` (BUDGETS_JSON). Checked
# here too, before the dispatch, so a spent week neither starts the route nor takes the cooldown.
#
# Reads: REPO, GH_TOKEN, BOT_LOGIN, DEFAULT_BRANCH; FACTS (the collector's JSON), SEEN_FILE (its
# loop-health-seen values), STATE_FILE (the state issue's body, read-state.sh); COOLDOWN_HOURS,
# MAX_OPEN_REPORTS, HEALTH_LABEL, BUDGETS_JSON (budgets.weekly); NOW (epoch seconds) for tests.
# Writes outcome= and reason= to GITHUB_OUTPUT for the job's outcome line. Never acts on a run.
set -euo pipefail
here="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=SCRIPTDIR/../../lib/router-dispatch/router-dispatch.sh
source "${here}/../../lib/router-dispatch/router-dispatch.sh"
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "${here}/../../lib/markers/markers.sh"

: "${REPO:?REPO is required}" "${FACTS:?FACTS is required}"
out="${GITHUB_OUTPUT:-/dev/null}"
finish() {
  printf 'outcome=%s\nreason=%s\n' "$1" "$2" >>"$out"
  echo "$3"
  exit 0
}
whole() { case "${1:-}" in '' | *[!0-9]*) echo "$2" ;; *) echo "$1" ;; esac; }

now="${NOW:-$(date -u +%s)}"
cooldown="$(whole "${COOLDOWN_HOURS:-}" 6)"
max_open="$(whole "${MAX_OPEN_REPORTS:-}" 2)"
state_file="${STATE_FILE:-}"
if [ -z "$state_file" ] || [ ! -f "$state_file" ]; then
  state_file="$(mktemp)"
  : >"$state_file"
fi

[ -s "$FACTS" ] || finish no-action loop-health-incomplete "The collector wrote no facts; the loop-health audit is not started on facts it does not have."
complete="$(jq -r '.complete' "$FACTS")"
start="$(jq -r '.trigger.start' "$FACTS")"
why="$(jq -r '.trigger.why // ""' "$FACTS")"

# What the collector saw, kept on the state issue whatever is decided next, so the next belt
# knows a fingerprint it has met. Only from complete facts: a partial read would drop counts.
if [ "$complete" = true ] && [ -n "${SEEN_FILE:-}" ] && [ -f "$SEEN_FILE" ]; then
  BLOCK=loop-health-seen VALUES="$(cat "$SEEN_FILE")" GITHUB_OUTPUT=/dev/null bash "${here}/../../lib/loop-state/write-state.sh"
fi

[ "$complete" = true ] || finish no-action loop-health-incomplete "The collector could not read all of the loop's history; the loop-health audit waits for a complete read (FR-027)."
[ "$start" = true ] || finish no-action loop-audit-not-warranted "Nothing new, recurring or alarming in the loop's history; no loop-health audit."

# One at a time: a dispatched loop-audit run still queued or running.
for status in queued in_progress waiting pending; do
  if ! live="$(gh api "repos/${REPO}/actions/workflows/work-router.yml/runs?status=${status}&per_page=100" \
    --jq '[.workflow_runs[] | select(.display_title == "dispatch: loop-audit")] | length')"; then
    finish no-action loop-health-incomplete "The router's ${status} runs could not be read, so whether a loop-health audit is running is unknown."
  fi
  [ "${live:-0}" -eq 0 ] || finish no-action loop-audit-cooling "A loop-health audit is already ${status}; one at a time."
done

last="$(marker_values loop-audit-last <"$state_file" | tail -n 1)"
if [ -n "$last" ] && last_epoch="$(date -u -d "$last" +%s 2>/dev/null)"; then
  if [ $((now - last_epoch)) -lt $((cooldown * 3600)) ]; then
    finish no-action loop-audit-cooling "The last loop-health audit started at ${last}, inside the ${cooldown}-hour cooldown."
  fi
fi

if ! open="$(gh api "repos/${REPO}/issues?state=open&labels=${HEALTH_LABEL:-loop-health}&per_page=100" \
  --jq '[.[] | select(.pull_request == null)] | length')"; then
  finish no-action loop-health-incomplete "The open loop-health reports could not be read."
fi
if [ "${open:-0}" -ge "$max_open" ]; then
  finish no-action loop-audit-backpressure "${open} loop-health reports are open (loopAudit.maxOpenReports is ${max_open}); no new audit until a person closes one."
fi

# The week's budget, through the router's own check; a route with no budget is never spent.
if [ -n "${BUDGETS_JSON:-}" ]; then
  budget_out="$(mktemp)"
  ROUTE=loop-audit GITHUB_OUTPUT="$budget_out" bash "${here}/../../router/check-budget/check-budget.sh"
  if [ "$(sed -n 's/^spent=//p' "$budget_out")" = true ]; then
    finish no-action budget-spent "$(sed -n 's/^detail=//p' "$budget_out")"
  fi
fi

if ! dispatch_route loop-audit "trigger-kind=triggered"; then
  finish failed dispatch-refused "Could not start the loop-health audit; the next belt will try again."
fi
started="$(date -u -d "@${now}" +%Y-%m-%dT%H:%M:%SZ)"
BLOCK=loop-audit-last VALUES="$started" GITHUB_OUTPUT=/dev/null bash "${here}/../../lib/loop-state/write-state.sh"
finish acted dispatched "Started the loop-health audit: ${why}."
