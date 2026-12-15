#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/gate/gate-review/decide-review-outcome.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The merge gate's verdict under `gate.mode: review` (feature 007 X08, FR-024), from what the
# agent wrote and the rules the workflow owns.
#
# In review mode the agent never pushes. It ranks each finding `blocker`, `major` or `minor`, one
# per line as `- [blocker] ...`, and says `approve` (or `merge`), `changes` or `review`. Then:
#
#   - Only blockers and majors request changes; minors are listed and do not hold anything. An
#     approval that lists a blocker or a major is a request for changes: the rule may make the
#     verdict stricter than the agent's, never looser (Principle III).
#   - A request for changes that lists no blocker or major is not an answer, and is invalid.
#   - A pull request that conflicts with its base is not approved, whatever the agent says: the
#     forge refuses the merge, and the conflict is apply-review's to resolve. Software Factory
#     Manager #768 (09/12/2026, incident I-89) was approved twice with `has_conflicts=true`.
#   - A person is not asked to resolve a conflict an agent can: when the pull request conflicts with
#     its base and every blocker and major finding is about that conflict, a `review` is a request
#     for changes (incident I-98, Software Factory Manager #949, 09/12/2026: three conflicts with
#     `dev`, each with its resolution written out, went to a person). This is the one place the rule
#     loosens the agent's verdict, and only to `changes`, which apply-review answers and the gate
#     reviews again. With no blocker or major at all the same holds (incident I-101, Software Factory
#     Manager #977, 10/12/2026: every earlier finding fixed, but a conflicting head has no CI run, so
#     the agent said `review` for want of CI): a person cannot judge a pull request the forge cannot
#     merge, and the gate reviews the resolved head again, with its CI, before anyone is asked.
#   - A person is not asked to make a change an agent can: when the agent says \`review\`, lists at
#     least one blocker or major finding, and every check a person must judge (2 Auth & Security,
#     3 API & Contracts, 5 CI/CD & Workflow, 6 Protected files, 8 Risk indicators) reads ✅, the
#     review is a request for changes (watch log 14/12/2026, Software Factory Manager #1215: one
#     major, a missing test, scored Tests and Confidence ⚠️ and went to a person). An assessment
#     table that cannot be read leaves the agent's \`review\` alone.
#   - A test the change adds or changes that passes on the base without it does not test the
#     change (feature 016 FR-013, BASE_TESTS=passes-on-base): an approval or a merge is a request
#     for changes, under either gate mode, and a request for changes needs no other finding.
#     A `review` stays a person's: the agent may have flagged something only a person judges.
#   - A promotion is not changed by apply-review: it carries changes that each passed the gate,
#     and a request for changes on it goes to a person instead.
#   - The rounds are capped. Each change request the gate has already made on this pull request
#     is one round; at the cap the request goes to a person rather than round again.
#
# Inputs: OUTCOME (the validator's), VALID, OUTPUT_FILE, COMMENT_TARGET, PR, PROMOTION,
# MAX_ROUNDS, GATE_REVIEW_MARKER, REPO, GH_TOKEN, HAS_CONFLICTS, BASE_TESTS (the base check's result).
# Outputs: outcome, valid, blockers, majors, minors, round (the one a change request would be),
# why (a sentence when the rule changed the agent's verdict), conflict (the change request must
# ask for the base to be merged in), base_tests (the change request must ask for tests that test
# the change).

set -euo pipefail

: "${REPO:?decide-review-outcome: REPO is required}"
: "${PR:?decide-review-outcome: PR is required}"
marker="${GATE_REVIEW_MARKER:-<!-- agent-merge-gate-review -->}"
max_rounds="${MAX_ROUNDS:-5}"
out="${GITHUB_OUTPUT:-/dev/stdout}"
outcome="${OUTCOME:-invalid}"
why=""
base_passes=false
[ "${BASE_TESTS:-}" = passes-on-base ] && base_passes=true

body=""
if [ -n "${OUTPUT_FILE:-}" ] && [ -f "$OUTPUT_FILE" ]; then
  body="$(jq -r --arg target "${COMMENT_TARGET:-$PR}" --arg pr "$PR" '
    [.items[]? | select(.type == "add_comment" and (.body | type == "string"))
      | select((.item_number | tostring) as $n | $n == $target or $n == $pr)] | .[0].body // ""' "$OUTPUT_FILE" | tr -d '\r')"
fi
count() { printf '%s\n' "$body" | grep -ciE "^[[:space:]]*[-*][[:space:]]+\[$1\]" || true; }
blockers="$(count blocker)"
majors="$(count major)"
minors="$(count minor)"
serious=$((blockers + majors))
# Blocker and major lines that are about the conflict with the base.
about_conflict="$(printf '%s\n' "$body" | grep -iE "^[[:space:]]*[-*][[:space:]]+\[(blocker|major)\]" | grep -ciE "conflict" || true)"
# Whether every check a person must judge reads ✅ in the assessment table: `yes`, `no`, or
# `unknown` when a row is missing or carries no status.
person_checks() {
  local n line status any_flag=false
  for n in 2 3 5 6 8; do
    line="$(printf '%s\n' "$body" | grep -E "^[[:space:]]*\|?[[:space:]]*${n}[[:space:]]*(\||$(printf '\t'))" | sed -n 1p || true)"
    status="$(printf '%s' "$line" | grep -oE '✅|⚠|❌' | sed -n 1p || true)"
    [ -n "$status" ] || { echo unknown; return; }
    [ "$status" = "✅" ] || any_flag=true
  done
  if [ "$any_flag" = true ]; then echo no; else echo yes; fi
}

case "$outcome" in
  merge | approve)
    if [ "${HAS_CONFLICTS:-false}" = true ]; then
      why="The agent said ${outcome}, but the pull request conflicts with its base, so the forge would refuse the merge; resolving the conflict is a change."
      outcome=changes
    elif [ "$base_passes" = true ]; then
      why="The agent said ${outcome}, but a test this change adds or changes passes on the base without it, so it does not test the change; a test that does is a change."
      outcome=changes
    elif [ "$serious" -gt 0 ]; then
      why="The agent said ${outcome} and listed ${blockers} blocker(s) and ${majors} major finding(s); those request changes."
      outcome=changes
    fi
    ;;
  review)
    if [ "${HAS_CONFLICTS:-false}" = true ] && [ "$about_conflict" -eq "$serious" ]; then
      why="The agent said review, but the pull request conflicts with its base and every blocker or major finding, if any, is that conflict, which apply-review resolves; that is a change, not a person's call (I-98, I-101)."
      outcome=changes
    elif [ "$serious" -gt 0 ] && [ "$(person_checks)" = yes ]; then
      why="The agent said review, but it listed ${blockers} blocker(s) and ${majors} major finding(s) and flagged none of the checks a person must judge (2, 3, 5, 6, 8); an agent can make those changes, and the gate reviews again."
      outcome=changes
    fi
    ;;
  changes)
    if [ "$serious" -eq 0 ] && [ "${HAS_CONFLICTS:-false}" != true ] && [ "$base_passes" != true ]; then
      why="The agent asked for changes and listed no blocker or major finding, so there is nothing to ask for."
      outcome=invalid
    fi
    ;;
esac

round=0
if [ "$outcome" = changes ]; then
  if [ "${PROMOTION:-false}" = true ]; then
    why="${why:+$why }A promotion is not changed by apply-review: it carries changes that each passed the gate, so it goes to a person."
    outcome=review
  else
    made="$(gh api --paginate "repos/${REPO}/pulls/${PR}/reviews?per_page=100" |
      MARKER="$marker" jq -s 'add // [] | [.[] | select((.state == "CHANGES_REQUESTED" or .state == "COMMENTED") and .user.type == "Bot" and ((.body // "") | contains(env.MARKER)))] | length')"
    round=$((made + 1))
    if [ "$round" -gt "$max_rounds" ]; then
      why="${why:+$why }The gate has already asked for changes ${made} time(s) on this pull request, the most this repository allows, so it goes to a person."
      outcome=review
    fi
  fi
fi

{
  echo "outcome=${outcome}"
  echo "valid=$([ "$outcome" != invalid ] && echo true || echo false)"
  echo "blockers=${blockers}"
  echo "majors=${majors}"
  echo "minors=${minors}"
  echo "round=${round}"
  echo "why=${why}"
  echo "conflict=$([ "$outcome" = changes ] && [ "${HAS_CONFLICTS:-false}" = true ] && echo true || echo false)"
  echo "base_tests=$([ "$outcome" = changes ] && [ "$base_passes" = true ] && echo true || echo false)"
} >>"$out"
echo "Review mode: ${outcome} (${blockers} blocker, ${majors} major, ${minors} minor)${why:+. $why}"
