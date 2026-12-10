#!/usr/bin/env bash
# Managed by @agenticfactorylabs/loop@0.5.1. Source: payload/actions/belt/sweeps/start-due-promotion.sh. Profile digest: de82a940d1dc. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The belt's sweep for changes waiting between stages: start promote when one waits and no
# promote run is waiting or running (feature 007 FR-185, T284). Under a chain this is the only
# thing that starts promote: its clock is off unless the profile names one.
#
# A promotion used to need its own clock, every ten or thirty minutes, and every tick was a run
# billed at least a minute whether or not anything waited (brief of 10/12/2026: 137 such runs a
# day on Software Factory Manager, nearly all with nothing to promote). A merge starts a belt at
# once (incident I-80), so this is where a promotion can start the moment it is due. The promote
# route still decides what is ready: soak, holds and a red stage are its (FR-031); this only
# asks whether anything could be. The heartbeat asks the same question from outside
# (`decidePromote`).
#
# Two questions, the cheap one first:
#
# 1. An open issue -- not a pull request -- carrying the merged label of any stage but the last,
#    and not the hold label (FR-051). Asked again on every belt while it is open, so a change
#    held by its soak, its stage's red CI or an open promotion is started again once that clears.
# 2. Failing that, each pair of adjacent stages, one compare call a pair: a change that landed on
#    the earlier stage and is not on the later one. This is what sees a change with no open issue
#    -- a person's own pull request, an issue closed early -- which the labels never show.
#
# "Ahead" in the second question is not "the compare lists commits". Under branch-chain every
# change promoted by cherry-pick stays listed for ever, because the next stage holds the same
# content under other identifiers (FR-032), so reading the list as work would start promote on
# every belt for the rest of the repository's life. The question is instead whether anything
# landed that promote has not looked at since it was due: the newest commit the earlier stage has
# ahead, by the time the forge wrote it (a rebase, squash or merge-commit landing is written at
# merge time), plus the later stage's soak, against the start of the last promote run. Promote
# reads every change on the stage whenever it runs, so one run after a landing is due is the whole
# of what a landing needs; a change it declined (no issue, held, red) waits for the next landing
# or a person, as it did on the clock. Left out of "landed": the loop's releases and reinstalls
# (`delivery/update-*`, `loop/reinstall-*`; every stage takes those directly) and the synchronisation merges that carry a later stage back into an
# earlier one (FR-082), whose content is the later stage's already. A false positive costs one
# promote run that finds nothing, once per landing, never once per belt.
#
# Reads: REPO, GH_TOKEN, DEFAULT_BRANCH, STAGES (comma-separated, in order), MERGED_STAGE_LABEL
# (with a `{stage}` placeholder), HOLD_LABEL, SOAK (`stage=duration` pairs), PROMOTE_CRON (the
# promotion clock, empty when it is off, so a promotion the schedule started counts too).
# Exits non-zero only when the forge refuses the dispatch; the belt turns that into a warning.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../../lib/router-dispatch/router-dispatch.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/router-dispatch/router-dispatch.sh"
# soak_for and duration_seconds, shared with promote-change.
# shellcheck source=SCRIPTDIR/../../lib/stages/stages.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/stages/stages.sh"

IFS=',' read -r -a raw_stages <<<"${STAGES:-}"
stages=()
for stage in "${raw_stages[@]}"; do
  stage="${stage// /}"
  [ -z "$stage" ] || stages+=("$stage")
done
if [ "${#stages[@]}" -lt 2 ]; then
  echo "This repository has one stage, so no change waits between stages."
  exit 0
fi
now="$(date -u +%s)"

# The promote runs among the router's newest hundred, newest first: whether one is live, and when
# the last one started. The unfiltered list: a filtered one leaves out runs waiting for approval
# (30/11/2026). A run older than the hundred counts as none, which costs at most one run that
# finds nothing.
scheduled="schedule ${PROMOTE_CRON:-}"
[ -n "${PROMOTE_CRON:-}" ] || scheduled="dispatch: promote"
runs="$(gh api "repos/${REPO}/actions/workflows/work-router.yml/runs?per_page=100" \
  --jq ".workflow_runs[] | select(.display_title == \"dispatch: promote\" or .display_title == \"${scheduled}\") | [.status, .created_at] | @tsv" 2>/dev/null | tr -d '\r' || true)"
last_start=0
while IFS=$'\t' read -r status created; do
  [ -n "${status:-}" ] || continue
  if [ "$status" != completed ]; then
    echo "A promote run is already waiting or running; it reads every stage."
    exit 0
  fi
  epoch="$(date -u -d "${created:-}" +%s 2>/dev/null || echo 0)"
  [ "$epoch" -le "$last_start" ] || last_start="$epoch"
done <<<"$runs"

start_promote() {
  if dispatch_route promote; then
    echo "$1; started promote."
    exit 0
  fi
  echo "::warning::$1, and the forge refused the promote dispatch."
  exit 1
}

# 1. The issues.
labels=()
for stage in "${stages[@]:0:${#stages[@]}-1}"; do
  labels+=("${MERGED_STAGE_LABEL/'{stage}'/$stage}")
done
wanted="$(printf '%s\n' "${labels[@]}" | jq -R . | jq -sc .)"
if listed="$(gh api --paginate "repos/${REPO}/issues?state=open&per_page=100" \
  --jq ".[] | select(.pull_request == null)
         | select([.labels[].name] as \$names | (\$names | any(. as \$n | ${wanted} | index(\$n))) and (\$names | index(\"${HOLD_LABEL:-hold}\") | not))
         | .number")"; then
  issues="$(printf '%s\n' "$listed" | tr -d '\r' | grep -v '^$' | tr '\n' ' ' | sed 's/ $//' || true)"
  [ -z "$issues" ] || start_promote "Issue(s) ${issues} wait between stages"
else
  echo "::warning::Could not list the open issues; the stages are still compared."
fi

# 2. The stages, pair by pair. The commits a compare lists are oldest first, so a long list is
# read from its last page, where the newest landing is.
# shellcheck disable=SC2016 # jq's own variables
landed='def loop_own: (.commit.message // "") as $m
    | ($m | test("^(Reinstall: |Update to Software Factory |sync: carry )"))
      or ((.parents | length) > 1 and ($m | test("^Merge pull request #[0-9]+ from [^ ]+/(sync/|loop/reinstall-|delivery/update-)")));
  .commits[] | select(loop_own | not) | .commit.committer.date'
due_pairs=()
for index in "${!stages[@]}"; do
  [ "$index" -gt 0 ] || continue
  previous="${stages[index - 1]}"
  next="${stages[index]}"
  if ! answer="$(gh api "repos/${REPO}/compare/${next}...${previous}?per_page=100" \
    --jq "\"\\(.total_commits)\", (${landed})" 2>/dev/null | tr -d '\r')"; then
    echo "::warning::Could not compare ${next} with ${previous}; the next belt will look again."
    continue
  fi
  total="$(printf '%s\n' "$answer" | awk 'NR == 1')"
  dates="$(printf '%s\n' "$answer" | awk 'NR > 1')"
  if [ "${total:-0}" -gt 100 ] 2>/dev/null; then
    dates="$(gh api "repos/${REPO}/compare/${next}...${previous}?per_page=100&page=$(((total + 99) / 100))" \
      --jq "\"\\(.total_commits)\", (${landed})" 2>/dev/null | tr -d '\r' | awk 'NR > 1' || true)"
  fi
  newest=0
  while IFS= read -r date; do
    [ -n "$date" ] || continue
    epoch="$(date -u -d "$date" +%s 2>/dev/null || echo 0)"
    [ "$epoch" -le "$newest" ] || newest="$epoch"
  done <<<"$dates"
  if [ "$newest" -eq 0 ]; then
    echo "${previous} → ${next}: nothing has landed on ${previous} that ${next} lacks."
    continue
  fi
  due=$((newest + $(duration_seconds "$(soak_for "$next")")))
  if [ "$due" -gt "$now" ]; then
    echo "${previous} → ${next}: the newest change on ${previous} soaks for ${next} until $(date -u -d "@${due}" +%H:%MZ); a belt after that starts promote."
  elif [ "$last_start" -ge "$due" ]; then
    echo "${previous} → ${next}: promote has run since the newest change on ${previous} was due, and decided it."
  else
    due_pairs+=("${previous} → ${next}")
  fi
done

if [ "${#due_pairs[@]}" -eq 0 ]; then
  echo "No change waits between stages."
  exit 0
fi
start_promote "A change landed on $(printf '%s, ' "${due_pairs[@]}" | sed 's/, $//') that promote has not looked at since it was due"
