#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/stages/stage-merge/close-carried-issues.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Close every issue a change carried into the stage this repository ends on (FR-051).
#
# Under `env-promotion` the merge that reaches the closing stage reaches it for all of them at
# once. One `gh` call each, and a close that fails does not take the rest with it: the issues are
# independent and a half-closed set with an error is better than a set nobody closed.
#
# An issue whose story has a `## Checked after release` section (007 T282, FR-181) gets a comment
# first, naming those checks: they are a person's to make against the live system now that the
# change has shipped, and nothing else would remind anyone of them.
#
# Environment: GH_TOKEN, REPO, ISSUES (one per line).

set -euo pipefail
while IFS= read -r issue; do
  [ -n "$issue" ] || continue
  if body="$(gh issue view "$issue" --repo "$REPO" --json body --jq '.body')"; then
    checks="$(printf '%s\n' "$body" | tr -d '\r' | awk '/^## Checked after release[[:space:]]*$/ { on = 1; next } /^## / { on = 0 } on')"
    if [ -n "$(printf '%s' "$checks" | tr -d '[:space:]')" ]; then
      comment="$(printf '<!-- agent-checked-after-release -->\nThis change has reached the stage this repository ends on. These checks were left for a person to make against the live system after release:\n\n%s\n' "$checks")"
      gh issue comment "$issue" --repo "$REPO" --body "$comment" ||
        echo "::warning::Issue #${issue}: the checks left for after release could not be posted."
    fi
  else
    echo "::warning::Issue #${issue}: its body could not be read, so any checks left for after release were not posted."
  fi
  if gh issue close "$issue" --repo "$REPO" --reason completed; then
    echo "Issue #${issue} closed: its change reached the stage this repository ends on."
  else
    echo "::warning::Issue #${issue} reached the closing stage but could not be closed."
  fi
done <<< "$ISSUES"
