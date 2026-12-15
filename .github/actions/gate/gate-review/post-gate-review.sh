#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/gate/gate-review/post-gate-review.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The merge gate's change request under `gate.mode: review` (feature 007 X08, FR-024): its
# severity-ranked findings as a pull-request review that requests changes, submitted with the
# App token so the review is an event. The router sends a submitted review to apply-review,
# whose subject step counts this one -- a bot's review carrying the gate's marker -- as the one
# bot change request it answers (FR-118). apply-review makes the change, CI runs, and the gate
# reviews again.
#
# Inputs: REPO, PR, GH_TOKEN (the App's), OUTPUT_FILE, COMMENT_TARGET, GATE_REVIEW_MARKER, ROUND,
# MAX_ROUNDS, RUN_URL, CONFLICT and BASE (a conflict with the base is always asked for, whether or
# not the agent listed it: incident I-89), BASE_TESTS_PASSING and BASE_TESTS_BASE (the tests that
# pass on the base without the change, one blocker each: feature 016 FR-013), GATE_MODE. Fails when the forge refuses the review, so the caller can hand the pull
# request to a person instead.
#
# A pull request the App opened itself is one the forge will not let it request changes on ("Can
# not request changes on your own pull request"). Since the move to one App per organisation
# (decision D19) that is every pull request implement opens, so every change request was refused
# and every `changes` verdict went to a person (incident I-93, Software Factory Manager #864). The
# same findings then go in as a review comment: it carries the marker, the router sends its
# submission to apply-review like any review, and apply-review, the round count and the belt's
# retry count the gate's marked comment review as its change request.

set -euo pipefail

: "${REPO:?post-gate-review: REPO is required}"
: "${PR:?post-gate-review: PR is required}"
marker="${GATE_REVIEW_MARKER:-<!-- agent-merge-gate-review -->}"

body=""
if [ -n "${OUTPUT_FILE:-}" ] && [ -f "$OUTPUT_FILE" ]; then
  body="$(jq -r --arg target "${COMMENT_TARGET:-$PR}" --arg pr "$PR" '
    [.items[]? | select(.type == "add_comment" and (.body | type == "string"))
      | select((.item_number | tostring) as $n | $n == $target or $n == $pr)] | .[0].body // ""' "$OUTPUT_FILE" | tr -d '\r')"
fi
# The agent's assessment is the findings. Its marker lines and its Verdict line are the gate's
# vocabulary on the issue, and in a review body the belt would read them as a second verdict.
findings="$(printf '%s\n' "$body" | { grep -v -e '<!-- agent-merge-gate' || true; } | sed 's/\*\*Verdict:\*\*/**Agent verdict:**/g')"

file="$(mktemp)"
{
  echo "$marker"
  if [ "${GATE_MODE:-review}" = review ]; then
    echo "**Merge gate review, round ${ROUND:-1} of ${MAX_ROUNDS:-?}.** The gate does not push in this repository: it asks for what the change needs, apply-review makes it, and the gate reviews again when CI has run. Every blocker and major finding below must be addressed; the minor ones are listed for whoever wants them."
  else
    echo "**Merge gate review, round ${ROUND:-1} of ${MAX_ROUNDS:-?}.** A test this change adds or changes passes on the base without it, so it does not test the change. apply-review makes the change and the gate reviews again when CI has run. Every blocker and major finding below must be addressed; the minor ones are listed for whoever wants them."
  fi
  echo
  if [ "${CONFLICT:-false}" = true ]; then
    echo "- [blocker] This pull request conflicts with its base \`${BASE:-the base branch}\` -- merge \`origin/${BASE:-<base>}\` into the branch (never rebase), resolve every conflict deliberately, and run the verification commands."
    echo
  fi
  if [ -n "${BASE_TESTS_PASSING:-}" ]; then
    while IFS= read -r passing; do
      [ -n "$passing" ] || continue
      echo "- [blocker] \`$passing\` -- passes on the base \`${BASE_TESTS_BASE:0:12}\` without this change, so it does not test it. Make it fail without the change and pass with it."
    done <<<"$BASE_TESTS_PASSING"
    echo
  fi
  printf '%s\n' "$findings"
  echo
  echo "[View this workflow run](${RUN_URL:-})"
} >"$file"

if refusal="$(gh pr review "$PR" --repo "$REPO" --request-changes --body-file "$file" 2>&1 >/dev/null)"; then
  echo "Requested changes on PR #${PR} (round ${ROUND:-1} of ${MAX_ROUNDS:-?})."
else
  case "$refusal" in
    *"own pull request"*)
      gh pr review "$PR" --repo "$REPO" --comment --body-file "$file" >/dev/null
      echo "The forge refused a change request on the App's own PR #${PR}, so the findings went in as the gate's review comment (round ${ROUND:-1} of ${MAX_ROUNDS:-?}, incident I-93)."
      ;;
    *)
      printf '%s\n' "$refusal" >&2
      rm -f "$file"
      exit 1
      ;;
  esac
fi
rm -f "$file"
