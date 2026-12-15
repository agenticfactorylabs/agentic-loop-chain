#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/audit/audit-changed/audit-changed.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Whether a scheduled code audit has anything new to read (feature 015 FR-037). The newest audit
# report, open or closed, names the commit it read (`<!-- audited-at: <sha> -->`, written by
# mark-audited.sh). When the default branch's head is still that commit the audit would read what it
# read last time, so it is skipped and the reason recorded is `nothing-changed`. A report with no
# stamp, no report, or a read that fails all mean "run": a skipped audit is the costlier mistake.
#
# Reads: REPO, GH_TOKEN, HEAD_SHA (the default branch's head), REPORT_LABEL (the label the audit's
# conclude job puts on its report, `audit`, which is not a profile label).
# Writes changed=true|false to GITHUB_OUTPUT. Never fails the run.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/markers/markers.sh"

: "${REPO:?REPO is required}"
out="${GITHUB_OUTPUT:-/dev/null}"
head_sha="${HEAD_SHA:-}"

last=""
if [ -n "$head_sha" ]; then
  body="$(gh api "repos/${REPO}/issues?state=all&labels=${REPORT_LABEL:-audit}&sort=created&direction=desc&per_page=1" \
    --jq '.[0].body // ""' 2>/dev/null || true)"
  last="$(printf '%s' "$body" | marker_values audited-at | tail -n 1)"
fi

if [ -n "$last" ] && [ "$last" = "$head_sha" ]; then
  echo "changed=false" >>"$out"
  echo "audit: the default branch is still ${head_sha}, the commit the last report read; nothing changed."
  OUTCOME=no-action ROUTE=audit SUBJECT=- REASON=nothing-changed \
    DETAIL="The default branch has not moved since the last audit report read ${head_sha}; the audit did not run." \
    bash "$(dirname "${BASH_SOURCE[0]}")/../../outcome/record-outcome/record-outcome.sh" ||
    echo "::warning::audit: could not record the outcome (nothing-changed)."
  exit 0
fi
echo "changed=true" >>"$out"
echo "audit: ${head_sha:-the head} is not the commit the last report read (${last:-none}); the audit runs."
