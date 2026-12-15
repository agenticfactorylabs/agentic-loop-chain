#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/gate/merge-gate/ci-run-for-head.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Is the CI run the gate was handed a run of the head it assesses? Sourced, never run.
#
# A gate is dispatched by a CI run's end and then waits its turn on the merge belt. By the time it
# starts, the pull request may have a newer head with a CI run of its own, and judging the old run
# assesses code that is no longer there (incident I-99, Software Factory Manager #973 for #909,
# 10/12/2026: the gate read a red run of a commit the branch had already fixed, found nothing it
# could explain, and parked the issue for a person while CI was green on the head).
#
#   ci_run_is_for_head <run-id> <head-sha>
#
# Reads REPO. Answers 0 when the run is of that head, or when either is unknown or the run cannot be
# read (the caller keeps what it was given); 1 when the run is of another commit.
ci_run_is_for_head() {
  local run_id="${1:-}" head="${2:-}" run_head
  if [ -z "$run_id" ] || [ -z "$head" ]; then return 0; fi
  run_head="$(gh api "repos/${REPO}/actions/runs/${run_id}" --jq '.head_sha' 2>/dev/null | tr -d '\r' || true)"
  if [ -z "$run_head" ] || [ "$run_head" = "$head" ]; then return 0; fi
  echo "::notice::CI run ${run_id} was of ${run_head:0:8}, not the head ${head:0:8} this gate assesses; reading the head's own CI instead (I-99)." >&2
  return 1
}
