#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/audit/collect-loop-health/excerpts.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Log excerpts for the loop-health audit's agent (feature 015 T036): for each fingerprint the
# collector found in a run, the tail of the failed job's log in its most recent run, written to
# DIRECTORY/<id>.log, so the agent reads evidence rather than fetching it. At most MAX_EXCERPTS
# fingerprints, LINES lines each. A read that fails leaves that excerpt out and says so; the
# facts themselves are already complete or not.
#
# Reads: REPO, GH_TOKEN, FACTS, DIRECTORY, MAX_EXCERPTS (7), LINES (80).
set -uo pipefail

: "${REPO:?REPO is required}" "${FACTS:?FACTS is required}"
directory="${DIRECTORY:-/tmp/gh-aw/agent/loop-health-logs}"
lines="${LINES:-80}"
mkdir -p "$directory"
# A job log carries terminal colour codes, and a recent gh refuses to print such a response
# without --allow-escape-sequences; an older gh has no such flag (incident I-17, and again on the
# first live loop-health run, 12/12/2026: every history read as incomplete, so no audit started).
log_flags=()
if gh api --help 2>&1 | grep -c -- '--allow-escape-sequences' >/dev/null; then log_flags=(--allow-escape-sequences); fi

jq -r --argjson max "${MAX_EXCERPTS:-7}" '
  [.fingerprints.items[] | select((.runs | length) > 0 and .job != "-")] | .[:$max][]
  | [.id, .job, ((.runs[0] | capture("/runs/(?<r>[0-9]+)")? | .r) // "")] | @tsv' "$FACTS" | tr -d '\r' |
  while IFS=$'\t' read -r id job run; do
    [ -n "$run" ] || continue
    jobs="$(gh api "repos/${REPO}/actions/runs/${run}/jobs?filter=all&per_page=100" \
      --jq '.jobs[] | select(.conclusion == "failure" or .conclusion == "cancelled") | [.id, .name] | @tsv' 2>/dev/null)" || {
      echo "::warning::loop-health: the jobs of run ${run} could not be read; no excerpt for ${id}."
      continue
    }
    job_id="$(printf '%s\n' "$jobs" | tr -d '\r' | awk -F'\t' -v job="$job" '$2 == job || $2 ~ ("/ " job "$") { print $1; exit }')"
    [ -n "$job_id" ] || continue
    if gh api "${log_flags[@]}" "repos/${REPO}/actions/jobs/${job_id}/logs" 2>/dev/null | tr -d '\r' | tail -n "$lines" >"${directory}/${id}.log"; then
      echo "loop-health: excerpt for ${id} from job ${job_id}."
    else
      rm -f "${directory}/${id}.log"
      echo "::warning::loop-health: the log of job ${job_id} could not be read; no excerpt for ${id}."
    fi
  done
exit 0
