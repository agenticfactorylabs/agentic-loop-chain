#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/audit/start-docs-audit/start-docs-audit.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Start the documentation audit from the belt once it is due (feature 009 FR-028).
#
# No schedule: GitHub delivers a repository's schedules sparsely and late, so the audit's clock
# is a timestamp the belt compares on every run. It is due when neither a documentation report
# nor a docs-audit run has been created in the last EVERY_DAYS days. Both are read because a
# clean audit files nothing: counting reports alone would start one on every belt run once the
# last report aged. A late, missed or doubled belt changes nothing; the timestamps decide.
#
# Nothing changed (feature 015 FR-037): when the default branch's head is still the commit the last
# report read (its `<!-- audited-at: <sha> -->`, from mark-audited.sh), the audit would find what it
# found, so it is not started and the reason is nothing-changed.
#
# Reads: REPO, GH_TOKEN, DEFAULT_BRANCH, EVERY_DAYS (0 or empty is off), REPORT_LABEL;
#        BUDGETS_JSON and BOT_LOGIN, when some route has a weekly budget (feature 015 FR-011);
#        NOW (epoch seconds) for tests.
# Writes outcome= and reason= to GITHUB_OUTPUT for the job's outcome line. Never fails the run.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../../lib/router-dispatch/router-dispatch.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/router-dispatch/router-dispatch.sh"
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/markers/markers.sh"

out="${GITHUB_OUTPUT:-/dev/null}"
finish() {
  printf 'outcome=%s\nreason=%s\n' "$1" "$2" >>"$out"
  echo "$3"
  exit 0
}

every="${EVERY_DAYS:-0}"
case "$every" in '' | *[!0-9]*) every=0 ;; esac
[ "$every" -gt 0 ] || finish no-action docs-audit-not-due "docsAudit.everyDays is 0: the documentation audit is off."

now="${NOW:-$(date -u +%s)}"
since="$(date -u -d "@$((now - every * 86400))" +%Y-%m-%dT%H:%M:%SZ)"
title="dispatch: docs-audit"

# The newest documentation report, open or closed: when it was filed, and the commit it read.
newest="$(gh api "repos/$REPO/issues?state=all&labels=${REPORT_LABEL:-docs-audit}&sort=created&direction=desc&per_page=1" \
  --jq '.[0] // empty' 2>/dev/null || true)"
report="$(printf '%s' "$newest" | jq -r '.created_at // empty' 2>/dev/null || true)"
if [ -n "$report" ] && [[ "$report" > "$since" || "$report" == "$since" ]]; then
  finish no-action docs-audit-not-due "The last documentation report was filed at ${report}, within ${every} days; not due."
fi

# Any docs-audit run in the window, whatever its state: a clean run files nothing.
runs="$(gh api --paginate "repos/$REPO/actions/workflows/work-router.yml/runs?event=workflow_dispatch&created=%3E%3D${since}&per_page=100" \
  --jq ".workflow_runs[] | select(.display_title == \"$title\") | .created_at" 2>/dev/null || true)"
if [ -n "$runs" ]; then
  finish no-action docs-audit-not-due "A documentation audit started at $(printf '%s\n' "$runs" | awk 'NR <= 1'), within ${every} days; not due."
fi

# Due, and its weekly budget spent: not started, so the router is not woken only to hold it
# (feature 015 FR-011). The router's own check holds it too.
if [ -n "${BUDGETS_JSON:-}" ]; then
  budget_out="$(mktemp)"
  ROUTE=docs-audit GITHUB_OUTPUT="$budget_out" bash "$(dirname "${BASH_SOURCE[0]}")/../../router/check-budget/check-budget.sh" || true
  if grep -qx 'spent=true' "$budget_out"; then
    finish no-action budget-spent "$(sed -n 's/^detail=//p' "$budget_out")"
  fi
fi

# Due by the clock; skipped when the branch has not moved since the last report read it.
audited="$(printf '%s' "$newest" | jq -r '.body // ""' 2>/dev/null | marker_values audited-at | tail -n 1)"
if [ -n "$audited" ]; then
  head_sha="$(gh api "repos/$REPO/commits/${DEFAULT_BRANCH:-HEAD}" --jq '.sha' 2>/dev/null || true)"
  if [ "$head_sha" = "$audited" ]; then
    finish no-action nothing-changed "The default branch is still ${audited}, the commit the last documentation report read; nothing changed."
  fi
fi

if dispatch_route docs-audit "trigger-kind=scheduled"; then
  finish acted dispatched "No documentation report or audit since ${since}; started the documentation audit."
fi
finish failed dispatch-refused "Could not start the documentation audit; the next belt will try again."
