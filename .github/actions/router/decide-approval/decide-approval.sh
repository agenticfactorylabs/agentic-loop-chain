#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/router/decide-approval/decide-approval.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Plan approval (feature 016 FR-004 to FR-006), installed only when `refine.requireApproval` is on.
# A refined plan waits with `awaiting-approval` until a person approves it; the bot never can.
#
# MODE=approve, on `approved` added to an issue carrying `awaiting-approval`:
#   accepted when the actor is not the App and not another bot, the actor's permission is write,
#   maintain or admin, and the issue is open. Both labels come off and `implement` goes on, as the
#   App, so the labeled event starts implement as refine's own label does (approval-accepted).
#   Otherwise `approved` comes off and a comment says why (approval-refused).
#   The loop rules' `labeller_trusted` is not used: it trusts the bot.
# MODE=withdraw, on a person's body edit or `refine` label on an issue carrying either label:
#   both labels come off, so the plan must be approved again (approval-withdrawn). After an edit the
#   App adds `refine`, so the plan is refined again; a person's `refine` label starts refine itself.
#   Nothing is withdrawn while an implement run holds the issue (the working label).
#
# Environment: GH_TOKEN (the App's: its label writes raise the events the router routes on), REPO,
# ISSUE, MODE, ACTOR, ISSUE_STATE, ISSUE_LABELS (the event's label names, a JSON list), TRIGGER
# (edited or labeled), BOT_LOGIN, READ_TOKEN (the workflow token, to read the actor's permission),
# AWAITING_LABEL, APPROVED_LABEL, IMPLEMENT_LABEL, REFINE_LABEL, WORKING_LABEL.
# Outputs: reason (approval-accepted, approval-refused or approval-withdrawn; empty when nothing
# was done), detail.
set -euo pipefail

: "${REPO:?REPO is required}" "${ISSUE:?ISSUE is required}" "${MODE:?MODE is required}"
awaiting="${AWAITING_LABEL:-awaiting-approval}"
approved="${APPROVED_LABEL:-approved}"
implement="${IMPLEMENT_LABEL:-implement}"
refine="${REFINE_LABEL:-refine}"
working="${WORKING_LABEL:?WORKING_LABEL is required}"
actor="${ACTOR:-}"
bot="${BOT_LOGIN:-}"
labels="${ISSUE_LABELS:-[]}"

has_label() { jq -e --arg name "$1" 'any(.[]; . == $name)' >/dev/null 2>&1 <<<"$labels"; }
remove_label() { gh api -X DELETE "repos/${REPO}/issues/${ISSUE}/labels/$(jq -rn --arg v "$1" '$v | @uri')" >/dev/null 2>&1 || true; }
add_label() { gh api -X POST "repos/${REPO}/issues/${ISSUE}/labels" -f "labels[]=$1" >/dev/null; }
comment() { gh api -X POST "repos/${REPO}/issues/${ISSUE}/comments" -f body="$1" >/dev/null; }

reason=""
detail=""
finish() {
  echo "decide-approval: #${ISSUE} ${reason:-nothing done}: ${detail}"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    {
      echo "reason=${reason}"
      echo "detail=${detail}"
    } >>"$GITHUB_OUTPUT"
  fi
  exit 0
}

case "$MODE" in
  approve)
    refusal=""
    if [ -z "$actor" ] || [ "$actor" = "$bot" ] || [ "$actor" = "${bot%\[bot\]}" ] || [[ "$actor" == *"[bot]" ]]; then
      refusal="a plan is approved by a person, never by the bot or another app"
    elif [ "${ISSUE_STATE:-open}" != "open" ]; then
      refusal="the issue is closed"
    else
      permission="$(GH_TOKEN="${READ_TOKEN:-${GH_TOKEN:-}}" gh api "repos/${REPO}/collaborators/${actor}/permission" --jq '.permission' 2>/dev/null || true)"
      case "$permission" in
        admin | maintain | write) ;;
        '') refusal="${actor}'s permission on this repository could not be read" ;;
        *) refusal="${actor} has ${permission} permission, and approval needs write access" ;;
      esac
    fi
    if [ -n "$refusal" ]; then
      remove_label "$approved"
      comment "The \`${approved}\` label was removed: ${refusal}. The plan is still waiting for approval by a person with write access to this repository."
      reason=approval-refused
      detail="$refusal"
      finish
    fi
    remove_label "$awaiting"
    remove_label "$approved"
    # Not the other way round: implement's eligibility check skips an issue still waiting.
    if ! add_label "$implement"; then
      add_label "$awaiting" || true
      echo "::error::decide-approval: ${implement} could not be added to #${ISSUE}; it is waiting for approval again." >&2
      exit 1
    fi
    reason=approval-accepted
    detail="${actor} approved the plan; the issue went to ${implement}."
    finish
    ;;
  withdraw)
    if [[ "$actor" == *"[bot]" ]] || [ "$actor" = "$bot" ]; then
      detail="the bot's own change does not withdraw an approval"
      finish
    fi
    if ! has_label "$awaiting" && ! has_label "$approved"; then
      detail="the issue is not waiting for approval"
      finish
    fi
    if has_label "$working"; then
      detail="an implement run holds the issue, so the approval stands"
      finish
    fi
    remove_label "$awaiting"
    remove_label "$approved"
    if [ "${TRIGGER:-}" = "edited" ]; then
      has_label "$refine" || add_label "$refine"
      comment "The description changed after the plan was refined, so the plan was withdrawn from approval and the issue is being refined again. It will need approval again."
      detail="${actor} edited the description; the plan was withdrawn and refine started."
    else
      detail="${actor} asked for changes with ${refine}; the plan was withdrawn."
    fi
    reason=approval-withdrawn
    finish
    ;;
  *)
    echo "::error::decide-approval: MODE must be approve or withdraw, not '${MODE}'." >&2
    exit 2
    ;;
esac
