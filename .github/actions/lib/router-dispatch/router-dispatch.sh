#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/lib/router-dispatch/router-dispatch.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Start one of the router's routes, the one way the loop does it (deep review P-07). Sourced, never
# run. Sixteen call sites each wrote the dispatch out and restated why, and they had drifted in
# what they sent and in whether a refusal ended the script.
#
# A dispatch runs the router file at the ref it names (FR-025), so the ref is always the default
# branch, whose router is the installed one: a stage branch's router may be older or newer.
#
#   dispatch_route <operation> [<input>=<value> ...]
#
# Reads REPO and DEFAULT_BRANCH (DISPATCH_REF overrides it for a caller that was handed the ref).
# Returns gh's status, and prints nothing, so a caller decides what a refusal means: one refused
# dispatch must not end a sweep (FR-131).
#
# An implement dispatch is not sent while a run for the same issue is queued, waiting or running,
# other than the caller's own run (GITHUB_RUN_ID) or a retry that run hands on (`retry-of=`). The
# belt's sweeps read the reservation label, which the run sets only once it reaches its reserve
# job: in that gap, every belt started the issue again, and each copy took an implement lane
# (incident I-81, Software Factory Manager #716 and #717, 09/12/2026: five runs for two issues, a
# lane held by a copy, and #717 queued behind #720). Answers 0, saying why on stderr.
implement_is_live() {
  local issue="$1" status id title
  for status in queued in_progress waiting pending; do
    while IFS=$'\t' read -r id title; do
      if [ -z "$id" ] || [ "$id" = "${GITHUB_RUN_ID:-}" ]; then continue; fi
      case "$title" in
        "Working (Implement): "*"(#${issue})" | "Working (Implement): #${issue}") return 0 ;;
      esac
    done < <(gh api "repos/${REPO}/actions/workflows/work-router.yml/runs?status=${status}&per_page=100" \
      --jq '.workflow_runs[] | [.id, .display_title] | @tsv' 2>/dev/null | tr -d '\r' || true)
  done
  return 1
}

dispatch_route() {
  local operation="$1" pair issue="" retry=""
  shift
  for pair in "$@"; do
    case "$pair" in issue-number=*) issue="${pair#*=}" ;; retry-of=*) retry="${pair#*=}" ;; esac
  done
  if [ "$operation" = implement ] && [ -n "$issue" ] && [ -z "$retry" ] && implement_is_live "$issue"; then
    echo "dispatch_route implement: #${issue} already has an implement run queued or running; not starting another." >&2
    return 0
  fi
  local ref="${DISPATCH_REF:-${DEFAULT_BRANCH:-}}"
  if [ -z "$ref" ]; then
    echo "::error::dispatch_route ${operation}: no ref; set DEFAULT_BRANCH" >&2
    return 2
  fi
  local args=(-f "ref=${ref}" -f "inputs[operation]=${operation}")
  for pair in "$@"; do
    args+=(-f "inputs[${pair%%=*}]=${pair#*=}")
  done
  gh api "repos/${REPO}/actions/workflows/work-router.yml/dispatches" --method POST "${args[@]}" >/dev/null
}
