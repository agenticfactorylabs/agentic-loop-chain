#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/router/check-budget/check-budget.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Whether a route's weekly budget is spent (feature 015 FR-011), read before the route starts.
#
# The belt's spend tally keeps the ISO week's totals per route on the loop's state issue
# (`spend-tally`, belt/spend-tally/tally.sh). A route with a budget is spent when its credits, or
# its amount in the budget's currency, reached the budget this week; the caller then records
# `outcome=no-action reason=budget-spent` and starts nothing. Runs resume in the next week.
#
# A route without a budget reads nothing. A tally from an earlier week counts as nothing spent,
# as does a state the forge would not return: the budget is a cost guard, and a forge error
# that stopped delivery would cost more than the runs one belt interval can add (POC mode). The
# tally lags by up to one belt interval, so a budget can be overrun by the runs in between.
# Unpriced runs are not in the amount, so a route with unpriced runs says so in the log.
#
# Environment: ROUTE, BUDGETS_JSON (`{"<route>": {"amount": n, "currency": "USD"} | {"credits": n}}`),
# REPO, GH_TOKEN, BOT_LOGIN; TALLY_NOW, the time to read the week from (tests).
# Outputs: spent (true or false), detail.
set -euo pipefail
here="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "${here}/../../lib/markers/markers.sh"

route="${ROUTE:-}"
budgets="${BUDGETS_JSON:-}"
[ -n "$budgets" ] || budgets='{}'
out="${GITHUB_OUTPUT:-/dev/null}"
finish() {
  printf 'spent=%s\ndetail=%s\n' "$1" "$2" >>"$out"
  echo "check-budget: $2"
  exit 0
}

budget="$(jq -c --arg route "$route" '.[$route] // empty' <<<"$budgets")"
[ -n "$budget" ] || finish false "${route:-this route} has no weekly budget."

now="${TALLY_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
week="$(date -u -d "$now" +%G-W%V)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
if ! STATE_FILE="${work}/state.md" GITHUB_OUTPUT="${work}/read.out" bash "${here}/../../lib/loop-state/read-state.sh"; then
  echo "::warning::check-budget: the loop's state could not be read; ${route} starts as if nothing were spent."
  finish false "The spend tally could not be read; ${route} was not held."
fi
tally="$(marker_values spend-tally <"${work}/state.md")"

line_value() { sed -n "s/^\(.* \)\{0,1\}$1=\([^ ]*\).*/\2/p" | awk 'NR == 1'; }
tally_week="$(grep '^week=' <<<"$tally" | line_value week || true)"
if [ "$tally_week" != "$week" ]; then
  finish false "No spend counted for ${route} in ${week} yet."
fi
row="$(grep "^route=${route} " <<<"$tally" || true)"
[ -n "$row" ] || finish false "No spend counted for ${route} in ${week} yet."

unpriced="$(line_value unpriced <<<"$row")"
if [ "$(jq -r 'has("credits")' <<<"$budget")" = "true" ]; then
  limit="$(jq -r '.credits' <<<"$budget")"
  used="$(line_value credits <<<"$row")"
  unit="credits"
else
  limit="$(jq -r '.amount' <<<"$budget")"
  unit="$(jq -r '.currency' <<<"$budget")"
  used="$(line_value "$unit" <<<"$row")"
  [ "${unpriced:-0}" = "0" ] || echo "check-budget: ${unpriced} of ${route}'s runs this week have no price and are not in the ${unit} figure."
fi
used="${used:-0}"
if jq -ne --argjson used "$used" --argjson limit "$limit" '$used >= $limit' >/dev/null; then
  finish true "${route} has spent ${used} of its ${limit} ${unit} weekly budget for ${week}; it resumes next week."
fi
finish false "${route} has spent ${used} of its ${limit} ${unit} weekly budget for ${week}."
