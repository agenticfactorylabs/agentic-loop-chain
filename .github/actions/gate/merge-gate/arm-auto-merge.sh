#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/gate/merge-gate/arm-auto-merge.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# A rule is holding the pull request, and a rule can still be satisfied (FR-080): mark it
# ready, so the forge merges it when the required review or check arrives.
#
# Armed on the assessed head only (FR-155): `--match-head-commit` makes the forge refuse to arm
# a pull request whose head has moved since the gate read it, and no head means no arming.
#
# A rule only a person can satisfy is named, and flagged. A ruleset's required reviewers for
# paths this pull request touches (`.github/**`, `deploy/**`, ...) wait on a person, and "nothing
# else is needed" left Software Factory Manager #986 (a promotion to `test` carrying a loop
# release, 10/12/2026, incident I-103) waiting two hours with nobody told: the comment says whose
# review the rule asks for, and the `review` label goes on the issue, or on a promotion itself.
#
# Environment: GH_TOKEN, REPO, PR, MERGE_METHOD, HEAD_SHA (the assessed head), REFUSAL (the
# forge's reason); BASE, ISSUE, PROMOTION and REVIEW_LABEL for the person rule (without BASE it
# is not read).
# Outputs: armed, arm_error (when it could not be armed), person_rule (`true` when a person's
# review was asked for).

set -euo pipefail
# The method is the profile's, chosen here rather than at merge time because with
# auto-merge the forge performs the merge later and takes the method now.
arm() {
  if ! [[ "${HEAD_SHA:-}" =~ ^[0-9a-fA-F]{40}$ ]]; then
    echo "the gate has no record of which commit it assessed, so it arms nothing."
    return 1
  fi
  gh pr merge "$PR" --repo "$REPO" "--${MERGE_METHOD}" --auto --match-head-commit "$HEAD_SHA" 2>&1
}
# The changed files a ruleset on BASE asks a person's review for, one `file (pattern)` a line.
# Bash's own matching: `*` crosses `/`, so `deploy/**` and `.github/**` match at any depth.
person_rule_files() {
  [ -n "${BASE:-}" ] || return 0
  local patterns files pattern file
  patterns="$(gh api "repos/${REPO}/rules/branches/${BASE}" --jq '[.[] | select(.type == "pull_request") | .parameters.required_reviewers[]? | .file_patterns[]?] | unique | .[]' 2>/dev/null)" || return 0
  [ -n "$patterns" ] || return 0
  files="$(gh api --paginate "repos/${REPO}/pulls/${PR}/files?per_page=100" --jq '.[].filename' 2>/dev/null)" || return 0
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    while IFS= read -r pattern; do
      # shellcheck disable=SC2053 # the pattern is matched as a glob on purpose
      if [[ "$file" == $pattern ]]; then
        echo "${file} (${pattern})"
        break
      fi
    done <<<"$patterns"
  done <<<"$files"
}

if armed="$(arm)"; then
  echo "armed=true" >> "$GITHUB_OUTPUT"
  needs_person="$(person_rule_files | sed -n '1,20p')"
  if [ -n "$needs_person" ]; then
    echo "person_rule=true" >> "$GITHUB_OUTPUT"
    target="${ISSUE:-}"
    [ "${PROMOTION:-false}" = true ] && target="$PR"
    gh pr comment "$PR" --repo "$REPO" --body "The merge gate found nothing to stop this pull request and has marked it ready: ${REFUSAL}

  A person's review is what it waits for: this repository's rules on \`${BASE}\` ask a named reviewer to approve changes to

  - ${needs_person//$'\n'/$'\n'  - }

  The forge merges it as soon as one of them approves. The \`${REVIEW_LABEL:-review}\` label is set so it is seen (incident I-103)."
    if [ -n "$target" ]; then
      gh api -X POST "repos/${REPO}/issues/${target}/labels" -f "labels[]=${REVIEW_LABEL:-review}" >/dev/null ||
        echo "::warning::PR #${PR}: could not label #${target} ${REVIEW_LABEL:-review}."
    fi
    echo "PR #${PR}: auto-merge armed (${MERGE_METHOD}); waiting for a person's review the rules on ${BASE} require."
  else
    echo "person_rule=false" >> "$GITHUB_OUTPUT"
    gh pr comment "$PR" --repo "$REPO" --body "The merge gate found nothing to stop this pull request and has marked it ready: ${REFUSAL}

  Nothing else is needed from the loop. Nothing about the issue has changed -- it is still reserved and still pending."
    echo "PR #${PR}: auto-merge armed (${MERGE_METHOD}); waiting for the rule to be satisfied."
  fi
else
  # The forge's own sentence, carried rather than guessed. There are at least two
  # causes and they want different remedies: `Auto merge is not allowed for this
  # repository` is the setting, off by default, and `Merge method rebase merging is
  # not allowed` is the profile's merge method against what the repository or a
  # ruleset permits -- observed 18/09/2026. Both refuse at once rather than
  # accepting and never completing, which is the good outcome; what would make it
  # expensive is a message that sent the reader to the wrong switch.
  echo "armed=false" >> "$GITHUB_OUTPUT"
  {
    echo 'arm_error<<GHAWEOF'
    printf '%s\n' "$armed" | awk 'NR <= 3'
    echo GHAWEOF
  } >> "$GITHUB_OUTPUT"
  echo "::warning::PR #${PR}: auto-merge could not be armed. ${armed}"
fi
