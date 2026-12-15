#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/audit/mark-audited/mark-audited.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Stamp an audit report with the commit it read (feature 015 FR-037): `<!-- audited-at: <sha> -->`
# on a line of its own at the end of the body. The code and the documentation audits' conclude jobs
# run it on the issue they filed, so the stamp is the loop's, not the model's. The next scheduled
# audit reads it (audit-changed.sh, start-docs-audit.sh) and skips when the default branch has not
# moved since.
#
# Reads: REPO, GH_TOKEN, ISSUE (the report's number), SHA (the commit the audit ran on).
# A report that already carries the stamp is left alone.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/markers/markers.sh"

: "${REPO:?REPO is required}" "${ISSUE:?ISSUE is required}" "${SHA:?SHA is required}"

body="$(gh api "repos/${REPO}/issues/${ISSUE}" --jq '.body // ""')"
if printf '%s' "$body" | marker_has audited-at "$SHA"; then
  echo "audit: #${ISSUE} already names ${SHA}."
  exit 0
fi
line="$(marker_line audited-at "$SHA")"
gh api -X PATCH "repos/${REPO}/issues/${ISSUE}" -f body="${body}"$'\n\n'"${line}" >/dev/null
echo "audit: #${ISSUE} stamped with the commit it read, ${SHA}."
