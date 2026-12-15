#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/learn/collect-findings/collect-findings.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The repeated-findings pass's facts (feature 016 FR-022, FR-023, contracts/learned-rules.md),
# decided by script before the agent starts: which kinds of gate finding recurred about one area.
#
# Reads the `gate-finding` markers the App wrote in the window, groups them by (check, area),
# counts the distinct pull requests in each, and keeps a group with at least MIN_OCCURRENCES. A
# finding that names no area (`-`) groups with nothing. A group is dropped while a proposal for it
# is open, or when one was closed or merged within the window (a person has just decided on it).
# At most three groups, the largest first, so one run proposes at most three rules.
#
# Environment: GH_TOKEN, REPO, BOT_LOGIN, WINDOW_DAYS, MIN_OCCURRENCES, PROPOSAL_LABEL,
# OUTPUT (default /tmp/gh-aw/agent/finding-groups.json), NOW (for tests).
# Outputs: groups (how many), complete (false when the forge could not be read).

set -euo pipefail
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/markers/markers.sh"

: "${REPO:?collect-findings: REPO is required}"
: "${BOT_LOGIN:?collect-findings: BOT_LOGIN is required}"
out="${GITHUB_OUTPUT:-/dev/stdout}"
output="${OUTPUT:-/tmp/gh-aw/agent/finding-groups.json}"
window="${WINDOW_DAYS:-30}"
minimum="${MIN_OCCURRENCES:-3}"
label="${PROPOSAL_LABEL:-learned-rule-proposal}"
mkdir -p "$(dirname "$output")"

now="${NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
since="$(date -u -d "@$(($(date -u -d "$now" +%s) - window * 86400))" +%Y-%m-%dT%H:%M:%SZ)"

fail() {
  echo "::warning::collect-findings: $1" >&2
  echo '[]' > "$output"
  { echo "groups=0"; echo "complete=false"; } >> "$out"
  exit 0
}

# Issue and pull request comments updated in the window, one JSON object per line.
comments="$(gh api --paginate "repos/${REPO}/issues/comments?since=${since}&per_page=100" \
  --jq '.[] | {login: .user.login, body: .body, created_at: .created_at, issue_url: .issue_url}' 2>/dev/null)" ||
  fail "the window's comments could not be read"
# Every proposal the pass has opened, open or not.
proposals="$(gh pr list --repo "$REPO" --label "$label" --state all --limit 200 \
  --json number,state,body,closedAt,mergedAt 2>/dev/null)" || fail "the open proposals could not be read"

jq -n --arg bot "$BOT_LOGIN" --arg since "$since" --argjson minimum "$minimum" \
  --argjson proposals "${proposals:-[]}" "${MARKERS_JQ}"'
  def fields: [splits(" ") | select(contains("=")) | {key: (split("=")[0]), value: (split("=")[1:] | join("="))}] | from_entries;
  def names: ["", "CI Status", "Auth & Security", "API & Contracts", "Tests", "CI/CD & Workflow",
    "Protected files", "Scope", "Risk indicators", "Mergeability", "Confidence"];
  # A group a person has a proposal for: open, or decided within the window.
  ([$proposals[]
    | select(.state == "OPEN" or ((.closedAt // .mergedAt // "") >= $since))
    | .body | marker_values("learned-rule-proposal") | fields | .group] | unique) as $held
  | [inputs
      | select(.login == $bot and .created_at >= $since)
      | (.issue_url | split("/") | last | tonumber) as $target
      | .body | marker_values("gate-finding") | fields
      | select((.check | test("^([1-9]|10)$")) and (.pr | test("^[0-9]+$")) and .area != null and .area != "-")
      | {check: (.check | tonumber), area, severity, pr: (.pr | tonumber), target: $target}]
  | group_by([.check, .area])
  | map({
      check: .[0].check,
      name: (names[.[0].check]),
      area: .[0].area,
      group: "\(.[0].check)/\(.[0].area)",
      count: ([.[].pr] | unique | length),
      prs: ([.[].pr] | unique),
      assessments: ([.[].target] | unique),
      severities: ([.[].severity] | unique)
    })
  | map(select(.count >= $minimum and ((.group) as $g | $held | index($g) | not)))
  | sort_by(-.count, .check, .area)
  | .[:3]' < <(printf '%s\n' "$comments" | awk 'NF') > "$output" || fail "the findings could not be grouped"

{ echo "groups=$(jq 'length' "$output" | tr -d '\r')"; echo "complete=true"; } >> "$out"
