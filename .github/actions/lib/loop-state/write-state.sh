#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/lib/loop-state/write-state.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Rewrite one named marker block of the loop's state issue (feature 015 FR-135), opening the
# issue when there is none. The block is every `<!-- BLOCK: value -->` line; VALUES, one per
# line, replaces them all, and an empty VALUES removes the block. Every other line is kept.
# Nothing is written when the block already holds exactly these values, so an hourly belt costs
# one read. A forge error fails the step (the FR-134 pattern): a write that silently did not
# happen would let a budget or a cooldown be spent twice.
#
# Environment: REPO, GH_TOKEN (the App's, so the issue is App-authored), BOT_LOGIN, BLOCK, VALUES;
# STATE_TITLE, the issue's title when it is opened. Outputs: issue, written (true or false).
set -euo pipefail
here="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=SCRIPTDIR/../markers/markers.sh
source "${here}/../markers/markers.sh"

: "${REPO:?REPO is required}" "${BOT_LOGIN:?BOT_LOGIN is required}" "${BLOCK:?BLOCK is required}"
markers_kind "$BLOCK" || exit 2
if [ "$BLOCK" = "loop-health" ]; then
  echo "::error::loop-state: loop-health marks the state issue itself and is not a block." >&2
  exit 2
fi
title="${STATE_TITLE:-Loop state}"

state_file="$(mktemp)"
read_output="$(mktemp)"
STATE_FILE="$state_file" GITHUB_OUTPUT="$read_output" bash "${here}/read-state.sh"
number="$(sed -n 's/^issue=//p' "$read_output")"

want="$(printf '%s\n' "${VALUES:-}" | tr -d '\r' | sed '/^[[:space:]]*$/d')"
have="$(marker_values "$BLOCK" <"$state_file")"

written=false
if [ -n "$number" ] && [ "$want" = "$have" ]; then
  echo "loop-state: ${BLOCK} on #${number} is unchanged; nothing written."
else
  # Every line but this block's markers, then the block, last.
  body="$(
    if [ -n "$number" ]; then
      jq -Rr --arg kind "$BLOCK" 'select(test("^ {0,3}<!-- " + $kind + ": .* -->[ \t]*$") | not)' <"$state_file"
    else
      printf '<!-- loop-health -->\n'
      printf 'The loop keeps its own state here: what the loop-health collector has seen, when the loop-health audit last ran, and the week'"'"'s spend. The belt rewrites it; do not edit or close it.\n\n'
    fi
    while IFS= read -r value; do
      [ -n "$value" ] && marker_line "$BLOCK" "$value"
    done <<<"$want"
  )"
  if [ -z "$number" ]; then
    if ! number="$(gh api -X POST "repos/${REPO}/issues" -f title="$title" -f body="$body" --jq '.number')"; then
      echo "::error::loop-state: the state issue could not be opened on ${REPO}." >&2
      exit 1
    fi
    echo "loop-state: opened the state issue #${number} with ${BLOCK}."
  else
    if ! gh api -X PATCH "repos/${REPO}/issues/${number}" -f body="$body" --jq '.number' >/dev/null; then
      echo "::error::loop-state: ${BLOCK} could not be written to #${number}." >&2
      exit 1
    fi
    echo "loop-state: rewrote ${BLOCK} on #${number}."
  fi
  written=true
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "issue=${number}"
    echo "written=${written}"
  } >>"$GITHUB_OUTPUT"
fi
