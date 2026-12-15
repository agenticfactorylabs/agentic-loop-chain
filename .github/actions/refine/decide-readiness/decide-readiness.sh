#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/refine/decide-readiness/decide-readiness.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Decide where a refined issue goes, and record its readiness on it (feature 016 FR-002 to FR-004,
# FR-031). The decision is the workflow's: the agent scores four parts, readiness-score.sh adds
# them, and the profile's threshold and approval switch decide. The score can only hold an issue
# back, never send one further than the profile allows (constitution III).
#
#   implement   the threshold is absent or met, and approval is off; or a person put `implement`
#               on the issue themselves, which the score never undoes (it is recorded, held=false)
#   held        a threshold is set and the score is below it or `none`: the issue goes to a person
#   approval    approval is on and the threshold, if any, is met: a person approves the plan first
#
# A workstream ticket (feature 013) is decided once, the same way, with its pieces in place of
# implement. Until approval can open the pieces (feature 016 T018, after T056), a ticket that
# would wait for approval is decided as implement.
#
# The marker `<!-- readiness: ... -->` is written to the issue body with the App token, in place:
# every earlier readiness marker line is dropped and the new one appended, so a re-refined issue
# carries one. Nothing is written when the body already ends with exactly this marker.
#
# Environment: GH_TOKEN (the App's), REPO, ISSUE, OUTCOME (complete or workstream),
# READINESS_JSON (readiness-score.sh's line), READINESS_THRESHOLD (0 to 100, or empty),
# REQUIRE_APPROVAL (true or false), IMPLEMENT_LABEL, REFINE_LABEL, BOT_LOGIN.
# Outputs: decision, held, score, remove_implement (true when the bot's own implement label must
# go because the issue is held), and comment (multi-line, the text a held or waiting issue gets).
set -euo pipefail
here="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "${here}/../../lib/markers/markers.sh"

: "${REPO:?REPO is required}" "${ISSUE:?ISSUE is required}" "${IMPLEMENT_LABEL:?IMPLEMENT_LABEL is required}"
outcome="${OUTCOME:-complete}"
threshold="${READINESS_THRESHOLD:-}"
case "$threshold" in
  '' | none) threshold="" ;;
  *[!0-9]*)
    echo "::error::decide-readiness: the threshold '${threshold}' is not a whole number." >&2
    exit 2
    ;;
esac
record="${READINESS_JSON:-}"
if [ -z "$record" ] || ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$record"; then
  record='{"score":"none","why":"no readiness record was read"}'
fi
score="$(jq -r '.score | tostring' <<<"$record")"
parts="$(jq -r 'if (.parts | type) == "array" then [.parts[] | "\(.name):\(.score)"] | join(",") else "problem:-,criteria:-,scope:-,information:-" end' <<<"$record")"

if ! issue="$(gh api "repos/${REPO}/issues/${ISSUE}")"; then
  echo "::error::decide-readiness: #${ISSUE} could not be read." >&2
  exit 1
fi

# Who put `implement` on the issue, if it carries it: the last time it was added. A person's own
# label stands whatever the score; the bot's, from an earlier refine, goes when the issue is held.
implement_by=""
if jq -e --arg label "$IMPLEMENT_LABEL" 'any(.labels[]?; .name == $label)' >/dev/null <<<"$issue"; then
  implement_by="$(gh api --paginate "repos/${REPO}/issues/${ISSUE}/events" \
    --jq ".[] | select(.event == \"labeled\" and .label.name == \"${IMPLEMENT_LABEL}\") | .actor.login" | tail -n 1 || true)"
  # Unread, the label is treated as a person's: the safe side is never to undo a person's word.
  [ -n "$implement_by" ] || implement_by="unread"
fi
bot="${BOT_LOGIN:-}"
person_implement=false
if [ -n "$implement_by" ] && [ "$implement_by" != "$bot" ] && [ "$implement_by" != "${bot%\[bot\]}" ] \
  && [ "$implement_by" != "github-actions[bot]" ]; then
  person_implement=true
fi

below=false
if [ -n "$threshold" ]; then
  if [ "$score" = "none" ] || [ "$score" -lt "$threshold" ]; then below=true; fi
fi

remove_implement=false
if [ "$person_implement" = true ]; then
  decision=implement
  echo "decide-readiness: #${ISSUE} carries ${IMPLEMENT_LABEL} from ${implement_by}; the score (${score}) is recorded and not enforced."
elif [ "$below" = true ]; then
  decision=held
  [ -n "$implement_by" ] && remove_implement=true
elif [ "${REQUIRE_APPROVAL:-false}" = "true" ] && [ "$outcome" != "workstream" ]; then
  decision=approval
else
  decision=implement
fi
held=false
[ "$decision" = held ] && held=true
echo "decide-readiness: #${ISSUE} scored ${score} against threshold ${threshold:-none}: ${decision}."

# The marker, rewritten in place.
marker="$(marker_line readiness "score=${score} threshold=${threshold:-none} held=${held} parts=${parts}")"
body="$(jq -r '.body // ""' <<<"$issue" | tr -d '\r')"
kept="$(jq -Rr 'select(test("^ {0,3}<!-- readiness: .* -->[ \t]*$") | not)' <<<"$body")"
# The substitution drops trailing newlines, so the marker sits one blank line below the text.
if [ -n "$kept" ]; then new_body="$(printf '%s\n\n%s' "$kept" "$marker")"; else new_body="$marker"; fi
if [ "$new_body" = "$body" ]; then
  echo "decide-readiness: #${ISSUE} already carries this readiness marker."
elif ! gh api -X PATCH "repos/${REPO}/issues/${ISSUE}" -f body="$new_body" --jq '.number' >/dev/null; then
  echo "::error::decide-readiness: the readiness marker could not be written to #${ISSUE}." >&2
  exit 1
fi

# What a held issue is told: the score, the threshold and every part that fell short.
comment=""
if [ "$decision" = held ]; then
  if [ "$score" = "none" ]; then
    why="$(jq -r '.why // "the readiness record could not be read"' <<<"$record")"
    comment="This issue was refined, but no readiness score could be read from the refinement (${why}), so it goes to a person instead of implement. This repository builds an issue only when it scores at least ${threshold} of 100."
  else
    comment="This issue was refined, but it scores ${score} of 100 for readiness, below this repository's threshold of ${threshold}, so it goes to a person instead of implement."
    comment+=$'\n\n| Part | Score | Why |\n|---|---|---|\n'
    comment+="$(jq -r '.parts[] | "| \(.name) | \(.score) of 25 | \(.reason | gsub("\\|"; "\\|")) |"' <<<"$record")"
  fi
  comment+=$'\n\n'"Improve the issue where it fell short and add \`${REFINE_LABEL:-refine}\` to refine it again, or add \`${IMPLEMENT_LABEL}\` yourself to build it as it stands."
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "decision=${decision}"
    echo "held=${held}"
    echo "score=${score}"
    echo "remove_implement=${remove_implement}"
    echo "comment<<READINESS_EOF"
    printf '%s\n' "$comment"
    echo "READINESS_EOF"
  } >>"$GITHUB_OUTPUT"
fi
