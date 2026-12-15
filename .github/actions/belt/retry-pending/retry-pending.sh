#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/belt/retry-pending/retry-pending.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Re-dispatch refine and implement runs that ended for a reason that passes (feature 007,
# FR-113). The hourly belt runs this.
#
# A worker whose run ends without an outcome for a transient reason -- the repository's daily
# AI-credit allowance, or a provider outage short enough to look like one -- keeps its route
# label and says so with a marked comment:
#
#   <!-- agent-retry-pending: <route> <credits|outage> -->
#
# and nothing else ever looked at it. Only label events start these routes, so the issue sat
# with a comment promising a retry that never came (incident I-05). This is the "later" in that comment.
#
# An issue is retried when, and only when:
#   - it is open, carries the route's label, and carries none of the working, review or hold
#     labels (a run holds it, a person has it, or a person stopped it);
#   - its newest comment is that marker, so anything since -- an outcome, a person -- stops it;
#   - the marker is at least RETRY_AFTER_MINUTES old;
#   - no router run for the issue is in flight.
# Outage retries are capped at RETRY_ATTEMPTS, after which the issue goes to a person with one
# marked comment saying so (which, being newer than the marker, ends the retries). A credits
# marker is not counted: no agent ran, nothing was spent, and the day's allowance resets on its
# own. A configuration marker (the run's setup failed before any agent) is not counted either,
# and waits CONFIG_RETRY_HOURS rather than the minutes window (009 FR-011).
#
# The slow lane (009 FR-011): an issue handed to a person because its outage budget ran out, with
# nothing said since, is tried once more every SLOW_RETRY_DAYS, at most SLOW_RETRIES_PER_SWEEP a
# sweep; 0 turns it off. A longer outage than the retry window outlasted the budget, and that
# should not be permanent. Anything a person says after the hand-over ends it.
#
# Every wait is measured from the marker's own time, never by counting sweeps, so a late, missed or
# doubled sweep changes nothing.
#
# RETRY_LANE=apply-review runs the apply-review lane instead (incident I-86), which the router
# calls only where apply-review is installed. Apply-review answers a change request on a pull
# request, not a label on an issue, and only the review event ever started it: a run that stopped
# on the daily AI-credit allowance (it says so with `<!-- agent-retry-pending: apply-review
# credits -->` on the issue), or a dispatch that was lost, left the change request open for ever.
# On 09/12/2026 three Software Factory Manager pull requests (#761, #763, #768) waited that way.
# A pull request is started again when, and only when:
#   - it is open, opened by a bot, on an implement branch (BRANCH_STEM);
#   - its newest change request on the current head has something written in it and is either a
#     person's with write access (the router's authorisation rule) or the merge gate's own under
#     `gate.mode: review` (the App's, with the gate's marker) -- the rule confirm-review-subject.sh
#     applies, so a push that answered it retires it here too;
#   - its issue is open and carries neither the working label nor hold, nor the review label set
#     after that change request (a person has it: a failed apply-review hands its issue to a person
#     that way, so one that keeps failing is not retried);
#   - the issue's newest comment is not the credits marker younger than RETRY_AFTER_MINUTES;
#   - no apply-review run for the pull request is queued or running (pr_review_in_flight).
# A pre-filter (decision D4): the worker's subject job re-reads what is still unanswered, and a
# dispatch for a change request already answered does nothing.
#
# Reads: REPO, GH_TOKEN, DEFAULT_BRANCH, WORKING_LABEL, REVIEW_LABEL, HOLD_LABEL,
#        RETRY_AFTER_MINUTES, RETRY_ATTEMPTS, CONFIG_RETRY_HOURS, SLOW_RETRY_DAYS,
#        SLOW_RETRIES_PER_SWEEP; RETRY_LANE, BRANCH_STEM, BOT_LOGIN and GATE_REVIEW_MARKER for the
#        apply-review lane; NOW (epoch seconds) for tests.
set -euo pipefail

# shellcheck source=SCRIPTDIR/../../lib/loop-rules/loop-rules.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/loop-rules/loop-rules.sh"
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/markers/markers.sh"
# shellcheck source=SCRIPTDIR/../../lib/router-dispatch/router-dispatch.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/router-dispatch/router-dispatch.sh"

now="${NOW:-$(date -u +%s)}"

retry_route() {
  local route="$1" issue newest at body age outages
  gh issue list --repo "$REPO" --label "$route" --state open --limit 100 --json number,labels \
    --jq ".[] | select([.labels[].name] | (index(\"${WORKING_LABEL}\") or index(\"${REVIEW_LABEL}\") or index(\"${HOLD_LABEL}\")) | not) | .number" |
    while IFS= read -r issue; do
      case "$issue" in '' | *[!0-9]*) continue ;; esac

      # Comments come oldest first, page by page, so the last line is the newest.
      newest="$(gh api "repos/$REPO/issues/$issue/comments?per_page=100" --paginate \
        --jq '.[] | [.created_at, .body] | @json' 2>/dev/null | tail -n 1 || true)"
      [ -n "$newest" ] || continue
      body="$(jq -r '.[1]' <<<"$newest")"
      lane="$(marker_values agent-retry-pending <<<"$body" | sed -n "s/^${route} //p" | tail -n 1)"
      [ -n "$lane" ] || continue

      at="$(jq -r '.[0]' <<<"$newest")"
      age=$(( (now - $(date -u -d "$at" +%s)) / 60 ))
      wait_minutes="$RETRY_AFTER_MINUTES"
      [ "$lane" != configuration ] || wait_minutes=$(( ${CONFIG_RETRY_HOURS:-24} * 60 ))
      if [ "$age" -lt "$wait_minutes" ]; then
        echo "#$issue: ${route} retry pending, ${age}m of ${wait_minutes}m waited."
        continue
      fi

      outages="$(gh api "repos/$REPO/issues/$issue/comments?per_page=100" --paginate \
        --jq "${MARKERS_JQ} .[] | select(.body | marker_has(\"agent-retry-pending\"; \"${route} outage\")) | .id" 2>/dev/null | grep -c . || true)"
      if [ "${outages:-0}" -ge "$RETRY_ATTEMPTS" ]; then
        echo "#$issue: ${route} ended without an outcome ${outages} times; handing it to a person."
        gh issue edit "$issue" --repo "$REPO" --add-label "$REVIEW_LABEL" >/dev/null 2>&1 ||
          echo "::warning::#${issue}: could not add ${REVIEW_LABEL}; it is not handed to a person."
        gh issue comment "$issue" --repo "$REPO" --body "<!-- agent-retry-exhausted: ${route} -->
Automated ${route} ended without an outcome ${outages} times in a row, each time for a reason that passes, so it is no longer retried at once. The issue now carries \`${REVIEW_LABEL}\`; remove it and re-add \`${route}\` to try again. Unless somebody says something here first, it is tried once more every ${SLOW_RETRY_DAYS:-7} days." >/dev/null 2>&1 || true
        continue
      fi
      if run_in_flight any "$issue"; then
        echo "#$issue: a run for it is already in flight."
        continue
      fi

      echo "#$issue: retrying ${route} (${outages} outage retr$([ "${outages:-0}" -eq 1 ] && echo y || echo ies) so far)."
      dispatch_route "$route" "issue-number=${issue}" ||
        echo "::warning::Could not retry ${route} on #${issue}; the next sweep will try again."
    done
}

# The slow lane: once a budget is spent, one more try every SLOW_RETRY_DAYS.
slow_lane() {
  local route="$1" issue newest at body age
  local slow_days="${SLOW_RETRY_DAYS:-7}" slow_per_sweep="${SLOW_RETRIES_PER_SWEEP:-3}"
  [ "$slow_days" -gt 0 ] && [ "$slow_per_sweep" -gt 0 ] || return 0
  # Process substitution, not a pipe: the count of slow retries must outlive the loop.
    while IFS= read -r issue; do
      case "$issue" in '' | *[!0-9]*) continue ;; esac
      [ "$slow_started" -lt "$slow_per_sweep" ] || { echo "Slow lane: ${slow_per_sweep} started this sweep; the rest wait for the next."; return 0; }
      newest="$(gh api "repos/$REPO/issues/$issue/comments?per_page=100" --paginate \
        --jq '.[] | [.created_at, .body] | @json' 2>/dev/null | tail -n 1 || true)"
      [ -n "$newest" ] || continue
      body="$(jq -r '.[1]' <<<"$newest")"
      marker_has agent-retry-exhausted "$route" <<<"$body" || continue
      at="$(jq -r '.[0]' <<<"$newest")"
      age=$(( (now - $(date -u -d "$at" +%s)) / 86400 ))
      if [ "$age" -lt "$slow_days" ]; then
        echo "#$issue: ${route} budget spent; slow retry in $(( slow_days - age )) day(s)."
        continue
      fi
      if run_in_flight any "$issue"; then
        echo "#$issue: a run for it is already in flight."
        continue
      fi
      echo "#$issue: slow retry of ${route} after ${age} day(s)."
      gh issue edit "$issue" --repo "$REPO" --remove-label "$REVIEW_LABEL" >/dev/null 2>&1 ||
        echo "::warning::#${issue}: could not remove ${REVIEW_LABEL} for the slow retry."
      gh issue comment "$issue" --repo "$REPO" --body "<!-- agent-retry-slow: ${route} -->
Trying \`${route}\` again: its retries ran out ${age} days ago, for reasons that pass, and nobody has said anything since." >/dev/null 2>&1 || true
      dispatch_route "$route" "issue-number=${issue}" ||
        echo "::warning::Could not slow-retry ${route} on #${issue}; the next sweep will try again."
      slow_started=$((slow_started + 1))
    done < <(gh issue list --repo "$REPO" --label "$route" --label "$REVIEW_LABEL" --state open --limit 100 --json number,labels \
    --jq ".[] | select([.labels[].name] | (index(\"${WORKING_LABEL}\") or index(\"${HOLD_LABEL}\")) | not) | .number")
}

# The apply-review lane (RETRY_LANE=apply-review): a change request nothing answered.
retry_apply_review() {
  local stem="${BRANCH_STEM:-agent/}" pr ref sha issue answer requested_at reviewer held labelled_at newest body at age permission
  export GATE_REVIEW_MARKER="${GATE_REVIEW_MARKER:-<!-- agent-merge-gate-review -->}"
  export REVIEW_LABEL
  gh api "repos/$REPO/pulls?state=open&per_page=100" --paginate \
    --jq '.[] | select(.user.type == "Bot") | [.number, .head.ref, .head.sha] | @tsv' |
    while IFS=$'\t' read -r pr ref sha; do
      case "$pr" in '' | *[!0-9]*) continue ;; esac
      case "$ref" in "$stem"*) ;; *) continue ;; esac
      issue="${ref#"$stem"}"
      issue="${issue%%[-/]*}"
      case "$issue" in '' | *[!0-9]*) continue ;; esac

      # The newest change request on the head: reviews come oldest first, page by page. The
      # gate's is a marked comment review on the App's own pull request (incident I-93).
      if ! answer="$(HEAD_SHA="$sha" gh api "repos/$REPO/pulls/$pr/reviews?per_page=100" --paginate \
        --jq '.[] | select((.state == "CHANGES_REQUESTED" or (.state == "COMMENTED" and .user.type == "Bot")) and .commit_id == env.HEAD_SHA
          and ((.body // "") | test("\\S"))
          and (.user.type == "User" or (.user.type == "Bot" and ((.body // "") | contains(env.GATE_REVIEW_MARKER)))))
          | [.submitted_at, .user.login, .user.type] | @tsv' | awk 'END { print }')"; then
        echo "::warning::#${pr}: could not read its reviews; the next sweep will try again."
        continue
      fi
      [ -n "$answer" ] || continue
      IFS=$'\t' read -r requested_at reviewer _ <<<"$answer"
      if [[ "$answer" == *$'\tBot' ]]; then
        [ "$reviewer" = "${BOT_LOGIN:-}" ] || { echo "#${pr}: its change request is ${reviewer}'s, not this loop's gate; leaving it."; continue; }
      else
        permission="$(gh api "repos/$REPO/collaborators/$reviewer/permission" --jq '.permission' 2>/dev/null || echo none)"
        case "$permission" in
          admin | maintain | write) ;;
          *) echo "#${pr}: its change request is ${reviewer}'s (${permission}), who may not start an agent here; leaving it."; continue ;;
        esac
      fi

      if ! held="$(gh api "repos/$REPO/issues/$issue" --jq '[.state] + [.labels[].name] | join(",")')"; then
        echo "::warning::#${pr}: could not read issue #${issue}; the next sweep will try again."
        continue
      fi
      case ",${held}," in
        *",closed,"*) continue ;;
        *",${WORKING_LABEL},"* | *",${HOLD_LABEL},"*)
          echo "#${pr}: issue #${issue} is held or reserved; leaving its change request."
          continue
          ;;
        *",${REVIEW_LABEL},"*)
          labelled_at="$(gh api "repos/$REPO/issues/$issue/events?per_page=100" --paginate \
            --jq '.[] | select(.event == "labeled" and .label.name == env.REVIEW_LABEL) | .created_at' 2>/dev/null |
            awk 'END { print }' || true)"
          if [ -z "$labelled_at" ] || [[ ! "$labelled_at" < "$requested_at" ]]; then
            echo "#${pr}: issue #${issue} went to a person after the change request; leaving it."
            continue
          fi
          ;;
      esac

      newest="$(gh api "repos/$REPO/issues/$issue/comments?per_page=100" --paginate \
        --jq '.[] | [.created_at, .body] | @json' 2>/dev/null | awk 'END { print }' || true)"
      if [ -n "$newest" ]; then
        body="$(jq -r '.[1]' <<<"$newest")"
        at="$(jq -r '.[0]' <<<"$newest")"
        if [[ "$at" > "$requested_at" ]] && marker_has agent-retry-pending "apply-review credits" <<<"$body"; then
          age=$(( (now - $(date -u -d "$at" +%s)) / 60 ))
          if [ "$age" -lt "$RETRY_AFTER_MINUTES" ]; then
            echo "#${pr}: apply-review waits for the AI-credit allowance, ${age}m of ${RETRY_AFTER_MINUTES}m waited."
            continue
          fi
        fi
      fi

      if pr_review_in_flight "$pr"; then
        echo "#${pr}: apply-review is already queued or running for it."
        continue
      fi

      echo "#${pr}: its change request of ${requested_at} has no answer; starting apply-review."
      dispatch_route apply-review "pr-number=${pr}" ||
        echo "::warning::Could not start apply-review on #${pr}; the next sweep will try again."
    done
}

if [ "${RETRY_LANE:-}" = apply-review ]; then
  retry_apply_review
  exit 0
fi

retry_route refine
retry_route implement
slow_started=0
slow_lane refine
slow_lane implement
