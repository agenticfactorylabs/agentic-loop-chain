#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/learn/conclude-learn-rules/conclude-learn-rules.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The repeated-findings pass's conclusion (feature 016 FR-024, FR-025, contracts/learned-rules.md).
# The agent worded one rule per group; this checks the wording and proposes each rule by pull
# request, which a person must merge. The groups are the collector's, read again here: the agent
# never chooses which groups are proposed.
#
# The agent's output is staged `create_issue` items: the title is the group (`<check>/<area>`)
# and the body the rule, a short imperative and a `Why:` line. A rule is refused when it is empty,
# longer than 600 characters, or holds a `>` (it would end an HTML comment in the document); a
# group with no rule, or a rule for no group, makes the whole output invalid.
#
# For each group: the branch `learned-rules/<check>-<area-slug>` from the default branch, the rule
# appended to LEARNED_RULES_PATH under `## <check name>: <area>` with its source pull requests, and
# a pull request carrying PROPOSAL_LABEL and `<!-- learned-rule-proposal: group=<group> -->`, with
# no issue marker: the merge gate hands a pull request with none to a person, and the document is
# a protected file besides.
#
# Environment: GH_TOKEN (the App's), REPO, GROUPS_FILE, OUTPUT_FILE, LEARNED_RULES_PATH,
# PROPOSAL_LABEL, RUN_URL.
# Outputs: outcome, reason, proposed (how many pull requests), detail.

set -euo pipefail
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/markers/markers.sh"

: "${REPO:?conclude-learn-rules: REPO is required}"
out="${GITHUB_OUTPUT:-/dev/stdout}"
path="${LEARNED_RULES_PATH:-.agents/learned-rules.md}"
label="${PROPOSAL_LABEL:-learned-rule-proposal}"
groups_file="${GROUPS_FILE:?conclude-learn-rules: GROUPS_FILE is required}"

finish() { { echo "outcome=$1"; echo "reason=$2"; echo "proposed=$3"; echo "detail=$4"; } >> "$out"; exit 0; }

groups="$(jq -c '.' "$groups_file" 2>/dev/null || echo '[]')"
[ "$(jq 'length' <<<"$groups")" -gt 0 ] || finish no-action learned-rules-nothing-due 0 "No kind of gate finding recurred often enough, or every one that did already has a proposal."

rules='[]'
if [ -n "${OUTPUT_FILE:-}" ] && [ -f "$OUTPUT_FILE" ]; then
  rules="$(jq -c '[.items[]? | select(.type == "create_issue") | {group: (.title // "" | gsub("^\\s+|\\s+$"; "")), rule: (.body // "" | gsub("\r"; "") | gsub("^\\s+|\\s+$"; ""))}]' "$OUTPUT_FILE")"
fi
problem="$(jq -r --argjson groups "$groups" '
  ([$groups[].group] | sort) as $want | ([.[].group] | sort) as $got
  | if $got != $want then "the rules name \($got | join(", ")) where the groups are \($want | join(", "))"
    else ([.[] | select((.rule | length) == 0 or (.rule | length) > 600 or (.rule | contains(">")))][0].group // "") as $bad
    | if $bad != "" then "the rule for \($bad) is empty, longer than 600 characters, or holds a \">\""
      else "" end
    end' <<<"$rules")"
[ -z "$problem" ] || finish failed invalid-input 0 "The agent's rules were refused: ${problem}. Nothing was proposed."

default="$(gh api "repos/${REPO}" --jq '.default_branch' | tr -d '\r')"
base_sha="$(gh api "repos/${REPO}/git/ref/heads/${default}" --jq '.object.sha' | tr -d '\r')"
# The document as the default branch has it, and its blob, which a change to it must name.
file_sha="$(gh api "repos/${REPO}/contents/${path}?ref=${default}" --jq '.sha' 2>/dev/null | tr -d '\r' || true)"
current=""
sha_args=()
if [ -n "$file_sha" ]; then
  sha_args=(-f "sha=${file_sha}")
  current="$(gh api "repos/${REPO}/contents/${path}?ref=${default}" --jq '.content' | tr -d '\r\n' | base64 -d)"
fi
if [ -z "$current" ]; then
  current="# Learned rules

Rules proposed from findings the merge gate raised again and again about one area, each merged by
a person. Every worker reads this document; the merge gate reads it from the base branch.
"
fi

proposed=0
links=()
while IFS= read -r group_json; do
  group="$(jq -r '.group' <<<"$group_json")"
  check="$(jq -r '.check' <<<"$group_json")"
  name="$(jq -r '.name' <<<"$group_json")"
  area="$(jq -r '.area' <<<"$group_json")"
  sources="$(jq -r '[.prs[] | "#\(.)"] | join(", ")' <<<"$group_json")"
  rule="$(jq -r --arg g "$group" '.[] | select(.group == $g) | .rule' <<<"$rules")"
  slug="$(printf '%s' "$area" | tr 'A-Z' 'a-z' | sed -E 's/[^a-z0-9]+/-/g; s/^-+|-+$//g')"
  branch="learned-rules/${check}-${slug:-root}"

  if ! gh api "repos/${REPO}/git/refs" -f "ref=refs/heads/${branch}" -f "sha=${base_sha}" >/dev/null 2>&1; then
    echo "::warning::conclude-learn-rules: the branch ${branch} already exists, so ${group} was not proposed again." >&2
    continue
  fi
  section="
## ${name}: ${area}

${rule}

From the merge gate's findings on ${sources}.
"
  content="${current%$'\n'}"$'\n'"${section}"
  gh api -X PUT "repos/${REPO}/contents/${path}" -f "message=Propose a learned rule: ${name} in ${area}" \
    -f "content=$(printf '%s' "$content" | base64 | tr -d '\n')" -f "branch=${branch}" \
    "${sha_args[@]}" >/dev/null
  body="$(marker_line learned-rule-proposal "group=${group}")
The merge gate raised the same kind of finding (check ${check}, ${name}) about \`${area}\` on ${sources}. This proposes a rule for it in \`${path}\`, which every worker reads.

A person decides: merge it to adopt the rule, edit it first, or close it to decline. The loop never merges it, and does not propose this rule again while it is open or for the window after it is closed.

[The run that proposed it](${RUN_URL:-})"
  url="$(gh pr create --repo "$REPO" --base "$default" --head "$branch" --label "$label" \
    --title "[bot] Learned rule: ${name} in ${area}" --body "$body" | tr -d '\r' | tail -n 1)"
  links+=("$url")
  proposed=$((proposed + 1))
done < <(jq -c '.[]' <<<"$groups")

[ "$proposed" -gt 0 ] || finish no-action learned-rules-nothing-due 0 "Every due group already had a proposal branch; nothing new was proposed."
finish acted learned-rule-proposed "$proposed" "Proposed ${proposed} learned rule(s) by pull request: ${links[*]}"
