#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/forge/close-issue/close-issue.sh. Profile digest: 533f501f068f. Update with software-factory update --force; consumer edits may be overwritten.
#
# Comments on an open issue and closes it as not planned (feature 016 FR-007, the outsider close).
# The issue's state is read first: one already closed -- a person got there first, or the event was
# delivered twice -- is left alone and nothing is written. Every write is fatal on failure, so a
# close that did not happen never reads as one that did.
#
# Environment: GH_TOKEN, REPO, ISSUE_NUMBER, BODY, GITHUB_OUTPUT.

set -euo pipefail

: "${ISSUE_NUMBER:?close-issue: ISSUE_NUMBER is required}"
: "${BODY:?close-issue: BODY is required}"

state="$(gh api "repos/$REPO/issues/$ISSUE_NUMBER" --jq '.state')"
if [ "$state" != "open" ]; then
  echo "closed=false" >> "$GITHUB_OUTPUT"
  echo "::notice::#$ISSUE_NUMBER is already $state; nothing was written."
  exit 0
fi

gh api "repos/$REPO/issues/$ISSUE_NUMBER/comments" -f body="$BODY" >/dev/null
# GitHub's own close reason, held in a variable: `list-reasons.sh` reads any `reason=` followed by
# a word as an outcome reason.
close_as="not_planned"
gh api --method PATCH "repos/$REPO/issues/$ISSUE_NUMBER" -f state=closed -f state_reason="$close_as" >/dev/null
echo "closed=true" >> "$GITHUB_OUTPUT"
echo "Closed #$ISSUE_NUMBER as not planned."
