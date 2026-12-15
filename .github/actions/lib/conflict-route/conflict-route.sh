#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/lib/conflict-route/conflict-route.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Where a bot pull request that conflicts with its base goes next, for the belt (incident I-105).
# Sourced, never run.
#
# The forge raises no `pull_request` or `pull_request_review` event for a pull request that
# conflicts with its base: no CI runs on it, and a person's review of it starts no workflow. So
# nothing the loop listens for happens, and the belt's no-CI rule handed it to a person with a
# message about the workflow token. Software Factory Manager #977 (10/12/2026): a person's change
# request asking for the conflict to be resolved, made twice while the branch conflicted, reached
# no apply-review either time.
#
# So the belt routes it itself, once per cause:
#   - a person's change request newer than the head, with no apply-review since: apply-review;
#   - otherwise, with no merge gate since the head was pushed: the merge gate, which asks for the
#     conflict to be resolved (I-98, I-101) or hands it to a person at the round cap.
# A run started since then is the answer already on its way, and nothing more is sent.
#
# Reads REPO, GH_TOKEN, DEFAULT_BRANCH. Needs lib/router-dispatch sourced (dispatch_route).

# route_ran_since <title> <since>: a router run with exactly this title was created at or after
# <since> (an ISO-8601 time).
route_ran_since() {
  local title="$1" since="$2" titles
  titles="$(gh api "repos/${REPO}/actions/workflows/work-router.yml/runs?created=%3E%3D${since}&per_page=100" \
    --jq '.workflow_runs[].display_title' 2>/dev/null | tr -d '\r')" || return 1
  grep -Fxq -- "$title" <<<"$titles"
}

# route_conflicting_pr <pr> <head sha>: dispatch what the conflicting pull request needs, if
# nothing already answers it. Prints what it did; returns dispatch_route's status.
route_conflicting_pr() {
  local pr="$1" head_sha="$2" pushed review_at operation title since
  pushed="$(gh api "repos/${REPO}/commits/${head_sha}" --jq '.commit.committer.date' 2>/dev/null | tr -d '\r')" || pushed=""
  # The newest decisive review by a person; it counts only if it asks for changes. A comment-only
  # review neither makes nor clears a change request.
  review_at="$(gh api --paginate "repos/${REPO}/pulls/${pr}/reviews?per_page=100" 2>/dev/null | jq -s -r '
    add // []
    | [.[] | select(.user.type == "User")
           | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")]
    | sort_by(.submitted_at) | last // {}
    | select(.state == "CHANGES_REQUESTED") | .submitted_at // empty' | tr -d '\r')" || review_at=""

  if [ -n "$review_at" ] && [[ "$review_at" > "$pushed" ]]; then
    operation=apply-review title="Working (Apply Review): PR #${pr}" since="$review_at"
  else
    operation=merge-gate title="Working (Merge Gate): PR #${pr}" since="$pushed"
  fi
  if [ -n "$since" ] && route_ran_since "$title" "$since"; then
    echo "PR #${pr} conflicts with its base; a ${operation} run has started since ${since}, so nothing more is sent."
    return 0
  fi
  echo "::notice::PR #${pr} conflicts with its base, so the forge raises no event for it; dispatching ${operation} (I-105)."
  dispatch_route "$operation" "pr-number=${pr}"
}
