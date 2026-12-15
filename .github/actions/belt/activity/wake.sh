#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/belt/activity/wake.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Wake a quiet or dormant repository on work (feature 015 FR-036, contracts/activity-state.md).
# The router runs this before handling a work event, guarded so an active repository whose
# LOOP_ACTIVE_AT is under an hour old pays nothing; this script checks the same rule again, so a
# guard that drifts costs a read, not a wrong write. The loop's own bot never wakes it: its
# comments and labels are the loop talking to itself.
#
# Environment: REPO, GH_TOKEN (the App's, asking actions_variables: write), BOT_LOGIN, ACTOR,
# ACTIVITY (vars.LOOP_ACTIVITY), ACTIVE_AT (vars.LOOP_ACTIVE_AT), SUBJECT (optional), NOW (epoch
# seconds, for tests). Output: woken (true when the state changed), written.
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

: "${REPO:?REPO is required}" "${BOT_LOGIN:?BOT_LOGIN is required}"
now="${NOW:-$(date -u +%s)}"
state="${ACTIVITY:-active}"
age="$(activity_age "${ACTIVE_AT:-}" "$now")"

out() { [ -z "${GITHUB_OUTPUT:-}" ] || printf 'woken=%s\nwritten=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"; }

if [ "${ACTOR:-}" = "$BOT_LOGIN" ]; then
  echo "activity: the loop's own event; it wakes nothing."
  out false false
  exit 0
fi
if [ "$state" = "active" ] && [ -n "$age" ] && [ "$age" -lt 3600 ]; then
  echo "activity: active, and marked so $((age / 60))m ago; nothing written."
  out false false
  exit 0
fi

activity_write active "$(activity_iso "$now")"
if [ "$state" != "active" ]; then
  echo "activity: woken from ${state} by ${ACTOR:-an event}."
  activity_record acted "${SUBJECT:--}" woken "Woken from ${state} by ${ACTOR:-an event}."
  out true true
else
  echo "activity: still active; the time it was last active is refreshed."
  out false true
fi
