#!/usr/bin/env bash
# Managed by @agenticfactorylabs/loop@0.5.1. Source: payload/actions/belt/sweeps/start-due-promotion.sh. Profile digest: 4bbedbf336d9. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The belt's sweep for changes waiting between stages: start promote when one waits and no
# promote run is waiting or running (feature 007 FR-183, T282).
#
# A promotion used to need its own clock, every ten or thirty minutes, and every tick was a run
# billed at least a minute whether or not anything waited (brief of 10/12/2026: 137 such runs a
# day on Software Factory Manager, nearly all with nothing to promote). A change that reaches a
# stage carries that stage's `merged-<stage>` label (FR-051), and a merge starts a belt at once
# (incident I-80), so this is where a promotion can start the moment it is due. The promote
# route still decides what is ready: soak, holds and a red stage are its (FR-031); this only
# asks whether anything could be. The heartbeat asks the same question from outside
# (`decidePromote`); here the repository needs no heartbeat to promote.
#
# Waiting means an open issue -- not a pull request -- carrying the merged label of any stage
# but the last, and not the hold label. The last stage's label is where a change ends, so it
# starts nothing. A strategy with one stage has nothing to promote between, and this says so.
#
# Reads: REPO, GH_TOKEN, DEFAULT_BRANCH, STAGES (comma-separated, in order), MERGED_STAGE_LABEL
# (with a `{stage}` placeholder), HOLD_LABEL, PROMOTE_CRON (the promotion clock, empty when it is
# off, so a promotion the schedule started counts as one already running).
# Exits non-zero only when the forge refuses the dispatch; the belt turns that into a warning.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../../lib/router-dispatch/router-dispatch.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/router-dispatch/router-dispatch.sh"

IFS=',' read -r -a stages <<<"${STAGES:-}"
if [ "${#stages[@]}" -lt 2 ]; then
  echo "This repository has one stage, so no change waits between stages."
  exit 0
fi

labels=()
for stage in "${stages[@]:0:${#stages[@]}-1}"; do
  stage="${stage// /}"
  [ -n "$stage" ] && labels+=("${MERGED_STAGE_LABEL/'{stage}'/$stage}")
done
wanted="$(printf '%s\n' "${labels[@]}" | jq -R . | jq -sc .)"

if ! listed="$(gh api --paginate "repos/${REPO}/issues?state=open&per_page=100" \
  --jq ".[] | select(.pull_request == null)
         | select([.labels[].name] as \$names | (\$names | any(. as \$n | ${wanted} | index(\$n))) and (\$names | index(\"${HOLD_LABEL:-hold}\") | not))
         | .number")"; then
  echo "::warning::Could not list the open issues, so no promotion was started; the next belt will look again."
  exit 0
fi
issues="$(printf '%s\n' "$listed" | tr -d '\r' | grep -v '^$' | tr '\n' ' ' | sed 's/ $//' || true)"
if [ -z "$issues" ]; then
  echo "No change waits between stages."
  exit 0
fi

# The unfiltered list: a filtered one leaves out runs waiting for approval (30/11/2026).
scheduled="schedule ${PROMOTE_CRON:-}"
[ -n "${PROMOTE_CRON:-}" ] || scheduled="dispatch: promote"
live="$(gh api "repos/${REPO}/actions/workflows/work-router.yml/runs?per_page=100" \
  --jq "[.workflow_runs[] | select(.display_title == \"dispatch: promote\" or .display_title == \"${scheduled}\") | select(.status != \"completed\")] | length" 2>/dev/null || echo "")"
if [ -n "$live" ] && [ "$live" != 0 ]; then
  echo "Issue(s) ${issues} wait between stages, and a promote run is already waiting or running."
  exit 0
fi

if dispatch_route promote; then
  echo "Issue(s) ${issues} wait between stages; started promote."
  exit 0
fi
echo "::warning::Issue(s) ${issues} wait between stages, and the forge refused the promote dispatch."
exit 1
