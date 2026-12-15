#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/belt/activity/lib.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Shared by wake.sh and decide.sh (feature 015, contracts/activity-state.md): writing the activity
# variables and recording the activity outcome. Source it; it defines functions only.

# shellcheck shell=bash

# Set one repository variable, creating it when it does not exist yet. The token must carry
# `actions_variables: write`. Fails (status 1) when the forge refuses both.
activity_set_variable() {
  local name="$1" value="$2"
  gh api -X PATCH "repos/${REPO}/actions/variables/${name}" -f name="$name" -f value="$value" >/dev/null 2>&1 ||
    gh api -X POST "repos/${REPO}/actions/variables" -f name="$name" -f value="$value" >/dev/null
}

# Write the state and the time it was last active; a failed write fails the step (FR-134).
activity_write() {
  local state="$1" active_at="$2"
  if ! { activity_set_variable LOOP_ACTIVITY "$state" && activity_set_variable LOOP_ACTIVE_AT "$active_at"; }; then
    echo "::error::activity: the activity state could not be written to ${REPO}; does the App token ask actions_variables: write?" >&2
    return 1
  fi
}

activity_record() {
  OUTCOME="$1" ROUTE=activity SUBJECT="${2:--}" REASON="$3" DETAIL="$4" \
    bash "$(dirname "${BASH_SOURCE[0]}")/../../outcome/record-outcome/record-outcome.sh" ||
    echo "::warning::activity: could not record the outcome ($3)."
}

# Seconds since an ISO 8601 time, or empty when the time is absent or unreadable.
activity_age() {
  local at="$1" now="$2" at_epoch
  [ -n "$at" ] || return 0
  at_epoch="$(date -u -d "$at" +%s 2>/dev/null)" || return 0
  echo $((now - at_epoch))
}

activity_iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
