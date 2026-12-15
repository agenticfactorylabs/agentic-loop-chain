#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/lib/loop-state/read-state.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Read the loop's state issue (feature 015 FR-135, data-model LoopStateIssue): the one open issue
# the App wrote, marked `<!-- loop-health -->`, whose body holds the belt's named marker blocks
# (`loop-health-seen`, `loop-audit-last`, `spend-tally`). Read a block with markers.sh:
# `marker_values spend-tally < "$STATE_FILE"`.
#
# Environment: REPO, GH_TOKEN, BOT_LOGIN; STATE_FILE, where the body is written (empty when there
# is no state issue yet). Outputs: issue (the number, empty when there is none) and body-file.
# A forge error fails the step: a reader that went on would take "no state" for "nothing seen".
set -euo pipefail
# shellcheck source=SCRIPTDIR/../markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../markers/markers.sh"

: "${REPO:?REPO is required}" "${BOT_LOGIN:?BOT_LOGIN is required}"
state_file="${STATE_FILE:-${RUNNER_TEMP:-/tmp}/loop-state.md}"

if ! issues="$(gh api --paginate "repos/${REPO}/issues?state=open&per_page=100" --jq '.[]')"; then
  echo "::error::loop-state: the open issues of ${REPO} could not be read, so the loop's state is unknown." >&2
  exit 1
fi

# The oldest, should a second ever be opened: the one every earlier run read.
current="$(jq -sc --arg bot "$BOT_LOGIN" "${MARKERS_JQ}"'
  [.[] | select(.pull_request == null and .user.login == $bot and ((.body // "") | marker_present("loop-health")))]
  | sort_by(.number) | .[0] // empty' <<<"$issues")"

if [ -z "$current" ]; then
  : >"$state_file"
  number=""
  echo "loop-state: no state issue yet."
else
  jq -r '.body // ""' <<<"$current" | tr -d '\r' >"$state_file"
  number="$(jq -r '.number' <<<"$current")"
  echo "loop-state: the state is on #${number}."
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "issue=${number}"
    echo "body-file=${state_file}"
  } >>"$GITHUB_OUTPUT"
fi
