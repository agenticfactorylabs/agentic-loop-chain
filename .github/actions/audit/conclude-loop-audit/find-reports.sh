#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/audit/conclude-loop-audit/find-reports.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The reports the loop-health audit's agent filed in this run (feature 015 FR-023): open issues
# created since the run started that name a fingerprint (finding-id.sh) and carry no health label
# yet, since the conclude step is what labels them. The collector then reads the history again
# with these left out, so what was known before the run decides what is filed.
#
# Reads: REPO, GH_TOKEN, SINCE (when the run started, ISO), HEALTH_LABEL.
# Writes reports= (space-separated numbers) to GITHUB_OUTPUT. A forge error fails the step.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/markers/markers.sh"
# shellcheck source=SCRIPTDIR/finding-id.sh
source "$(dirname "${BASH_SOURCE[0]}")/finding-id.sh"

: "${REPO:?REPO is required}" "${SINCE:?SINCE is required}"
reports="$(gh api "repos/${REPO}/issues?state=open&sort=created&direction=desc&per_page=30" | jq -r \
  --arg since "$SINCE" --arg health "${HEALTH_LABEL:-loop-health}" "${MARKERS_JQ}${FINDING_JQ}"'
  .[] | select(.pull_request == null and .created_at >= $since)
  | select(([.labels[].name] | index($health)) == null)
  | select(.body // "" | has_finding)
  | .number' | tr -d '\r' | tr '\n' ' ' | sed 's/ *$//')"
echo "find-reports: ${reports:-none} filed by this run."
printf 'reports=%s\n' "$reports" >>"${GITHUB_OUTPUT:-/dev/null}"
