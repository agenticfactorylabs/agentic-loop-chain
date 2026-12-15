#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/learn/collect-findings/assessments.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The merge gate's assessments each group cites, on disk before the agent starts (feature 016
# FR-023), so the agent words a rule from what the gate wrote and never fetches anything itself.
# One file per issue or pull request the assessments are on: the App's comments there that carry
# the gate's marker, newest last.
#
# Environment: GH_TOKEN, REPO, BOT_LOGIN, GROUPS (the collector's file), DIRECTORY,
# GATE_MARKER (default `<!-- agent-merge-gate -->`).

set -euo pipefail
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/markers/markers.sh"
: "${REPO:?assessments: REPO is required}"
: "${BOT_LOGIN:?assessments: BOT_LOGIN is required}"
directory="${DIRECTORY:-/tmp/gh-aw/agent/assessments}"
mkdir -p "$directory"
kind="${GATE_MARKER:-<!-- agent-merge-gate -->}"
kind="${kind#<!-- }"; kind="${kind% -->}"

while IFS= read -r target; do
  [ -n "$target" ] || continue
  gh api --paginate "repos/${REPO}/issues/${target}/comments?per_page=100" \
    --jq '.[] | {login: .user.login, body: .body}' 2>/dev/null |
    jq -rs --arg bot "$BOT_LOGIN" --arg kind "$kind" "${MARKERS_JQ}"'
      [.[] | select(.login == $bot and (.body | marker_present($kind))) | .body] | join("\n\n---\n\n")' \
    > "${directory}/${target}.md" || echo "::warning::assessments: the comments on #${target} could not be read." >&2
done < <(jq -r '[.[].assessments[]] | unique | .[]' "${GROUPS:-/tmp/gh-aw/agent/finding-groups.json}" | tr -d '\r')
