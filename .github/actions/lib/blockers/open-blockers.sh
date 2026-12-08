#!/usr/bin/env bash
# Managed by @agenticfactorylabs/loop@0.5.1. Source: payload/actions/lib/blockers/open-blockers.sh. Profile digest: 4bbedbf336d9. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The blockers of an issue that have not landed yet, as `#M #N` on one line (empty when none),
# FR-151. Reads the issue body on stdin; its blockers are what list-blockers.sh finds.
#
# A blocker has landed when its issue is closed, or when a pull request carrying its
# `implement-issue` marker has merged into BASE_BRANCH, the branch implement starts from. The
# dependent change is built on that branch, so that is where the blocker's code has to be. An
# issue closes only when its change reaches the last stage, so on a multi-stage repository
# waiting for the close held a dependent story for a whole promotion cycle, gates included,
# after its blocker's code was already in the base branch (incident I-11).
#
# Fails closed: a blocker whose state cannot be read is open, and a merged-pull-request list
# that cannot be read counts as no merges. Exits non-zero when the body cannot be parsed, so a
# caller never reads "no blockers" from a parser that did not run.
#
# Environment: GH_TOKEN, REPO (else GITHUB_REPOSITORY), BASE_BRANCH (empty: only a closed
# issue has landed); for a workstream piece, WORKSTREAMS_JSON and WORKSTREAM_TOKEN (below).
set -euo pipefail
# shellcheck source=SCRIPTDIR/../markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../markers/markers.sh"

repo="${REPO:-${GITHUB_REPOSITORY:?REPO or GITHUB_REPOSITORY is required}}"
base="${BASE_BRANCH:-}"

body="$(cat)"
blockers=$(bash "$(dirname "${BASH_SOURCE[0]}")/list-blockers.sh" <<<"$body")

merged=""
merged_read=false
open=""
for blocker in $blockers; do
  state=$(gh issue view "$blocker" --repo "$repo" --json state --jq .state 2>/dev/null || echo UNKNOWN)
  [ "$state" = "CLOSED" ] && continue
  if [ -n "$base" ] && [ "$merged_read" = false ]; then
    # Issue numbers named by the markers of pull requests merged into the base branch, read
    # once and only when some blocker is still open.
    merged=$(gh api "repos/$repo/pulls?state=closed&base=$base&per_page=100" --paginate \
      --jq "${MARKERS_JQ} .[] | select(.merged_at != null) | (.body // \"\") | marker_values(\"implement-issue\")" 2>/dev/null || true)
    merged_read=true
  fi
  grep -qx "$blocker" <<<"$merged" && continue
  open="${open} #${blocker}"
done
# Pieces in other members this issue waits on (feature 013 T014, FR-009): `<!-- workstream-depends-on:
# OWNER/NAME#N -->`. One has landed when its issue is closed, or when a pull request carrying its
# `implement-issue` marker has merged into that member's first stage (WORKSTREAMS_JSON). Read with
# WORKSTREAM_TOKEN, which reaches the members; without it, or unreadable, it is open.
if [ -n "${WORKSTREAMS_JSON:-}" ]; then
  while IFS= read -r reference; do
    reference="${reference%$'\r'}"
    [ -n "$reference" ] || continue
    member="${reference%#*}"
    number="${reference##*#}"
    stage="$(jq -r --arg member "$member" '[.[].members[] | select((.repository | ascii_downcase) == ($member | ascii_downcase)) | .firstStage] | first // ""' <<<"$WORKSTREAMS_JSON" | tr -d '\r')"
    landed=false
    if [ -n "${WORKSTREAM_TOKEN:-}" ]; then
      state=$(GH_TOKEN="$WORKSTREAM_TOKEN" gh issue view "$number" --repo "$member" --json state --jq .state 2>/dev/null || echo UNKNOWN)
      if [ "$state" = "CLOSED" ]; then
        landed=true
      elif [ -n "$stage" ]; then
        if GH_TOKEN="$WORKSTREAM_TOKEN" gh api "repos/$member/pulls?state=closed&base=$stage&per_page=100" --paginate \
            --jq "${MARKERS_JQ} .[] | select(.merged_at != null) | (.body // \"\") | marker_values(\"implement-issue\")" 2>/dev/null \
            | tr -d '\r' | grep -cx "$number" >/dev/null; then
          landed=true
        fi
      fi
    fi
    [ "$landed" = true ] || open="${open} ${reference}"
  done < <(marker_values workstream-depends-on <<<"$body")
fi
printf '%s\n' "${open# }"
