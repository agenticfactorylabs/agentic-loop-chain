#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/gate/merge-gate/return-conflict-to-gate.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The gate approved a pull request and the forge then said it conflicts: the base moved between
# the assessment and the merge. That conflict is the loop's, not a person's. The gate resolves a
# conflict it finds when it assesses (fix mode merges the base; review mode asks apply-review to),
# so the pull request goes back to the gate, which assesses it again against the new base.
#
# The router's conflict sweep does the same after a merge, but it skips a pull request whose gate
# is already running, and that running gate is this one: Software Factory Manager #768 was
# approved, #761 merged into dev under it, and the merge was refused and parked for a person
# (incident I-89, 09/12/2026).
#
# Once per head commit: a second refusal on the same head means the next gate did not resolve it
# either, so it falls through to the person path (`returned=false`).
#
# Environment: GH_TOKEN (reads the pull request, dispatches workflows), REPO, PR, HEAD_SHA,
# DEFAULT_BRANCH, COMMENT_TOKEN (optional, for the comment: GITHUB_TOKEN raises no event).
# Output: returned=true|false.

set -euo pipefail

# shellcheck source=SCRIPTDIR/../../lib/router-dispatch/router-dispatch.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/router-dispatch/router-dispatch.sh"

out="${GITHUB_OUTPUT:-/dev/stdout}"
marker="<!-- gate-conflict-returned: ${HEAD_SHA} -->"

seen="$(gh api "repos/${REPO}/issues/${PR}/comments?per_page=100" --paginate \
  --jq "[.[] | select(.body | contains(\"${marker}\"))] | length" 2>/dev/null | awk '{ s += $1 } END { print s + 0 }')"
if [ "${seen:-0}" -gt 0 ]; then
  echo "PR #${PR}: already returned to the gate once on ${HEAD_SHA}; a person has it now."
  echo "returned=false" >>"$out"
  exit 0
fi

if ! dispatch_route merge-gate "pr-number=${PR}"; then
  echo "::warning::PR #${PR}: the merge-gate dispatch was refused, so the conflict goes to a person."
  echo "returned=false" >>"$out"
  exit 0
fi

GH_TOKEN="${COMMENT_TOKEN:-$GH_TOKEN}" gh pr comment "$PR" --repo "$REPO" --body "${marker}
The merge gate approved this pull request, but its base moved before the merge and it now conflicts. The gate has been started again to resolve the conflict against the new base." >/dev/null ||
  echo "::warning::PR #${PR}: could not say so on the pull request; the gate was started again all the same."
echo "PR #${PR}: conflicts after the verdict; the merge gate was started again."
echo "returned=true" >>"$out"
