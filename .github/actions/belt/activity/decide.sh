#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/belt/activity/decide.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The belt's wind-down (feature 015 FR-034, contracts/activity-state.md): one GraphQL read says
# whether anything is in flight; if so the repository is active, otherwise its state follows the
# time since it was last active against the thresholds. It writes only on change.
#
# In flight: an open issue carrying a route label or a reservation (IN_FLIGHT_LABELS, which the
# projection fills with the route labels, the reservation label and the held-piece label), an open
# issue carrying a merged-<stage> label (a change waiting to be promoted), or an open pull request
# into a stage branch (STAGE_BRANCHES) or the default branch (DEFAULT_BRANCH). A backlog of unlabelled issues is
# not in flight: the loop cannot act on it until a person labels it, which wakes the repository.
#
# Environment: REPO, GH_TOKEN (the App's, asking actions_variables: write), ACTIVITY, ACTIVE_AT,
# QUIET_AFTER_HOURS, DORMANT_AFTER_DAYS, IN_FLIGHT_LABELS and STAGE_BRANCHES (comma-separated: a
# label may hold a space), DEFAULT_BRANCH, MERGED_STAGE_LABEL (the pattern, `merged-{stage}`), NOW
# (epoch seconds, for tests).
# Outputs: state, in-flight (a count), written.
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

: "${REPO:?REPO is required}"
now="${NOW:-$(date -u +%s)}"
state="${ACTIVITY:-active}"
case "$state" in active | quiet | dormant) ;; *) state=active ;; esac
quiet_after=$((${QUIET_AFTER_HOURS:-24} * 3600))
dormant_after=$((${DORMANT_AFTER_DAYS:-7} * 86400))
pattern="${MERGED_STAGE_LABEL:-}"
[ -n "$pattern" ] || pattern='merged-{stage}'
prefix="${pattern%%\{stage\}*}"
suffix="${pattern#*\{stage\}}"

# shellcheck disable=SC2016 # GraphQL variables, not shell ones
query='query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    issues(states: OPEN, first: 100) { nodes { number labels(first: 30) { nodes { name } } } }
    pullRequests(states: OPEN, first: 100) { nodes { number baseRefName } }
  }
}'
if ! data="$(gh api graphql -f query="$query" -F owner="${REPO%%/*}" -F name="${REPO#*/}")"; then
  echo "::error::activity: what is in flight on ${REPO} could not be read; the state is left as it is." >&2
  exit 1
fi

in_flight="$(jq -r --arg labels "${IN_FLIGHT_LABELS:-}" --arg branches "${STAGE_BRANCHES:-},${DEFAULT_BRANCH:-}" \
  --arg prefix "$prefix" --arg suffix "$suffix" '
  ($labels | split(",") | map(select(. != ""))) as $work
  | ($branches | split(",") | map(select(. != ""))) as $stages
  | def merged_stage: (length > ($prefix | length) + ($suffix | length)) and startswith($prefix) and endswith($suffix);
  [ (.data.repository.issues.nodes[]
       | select([.labels.nodes[].name] | any(. as $l | ($work | index($l)) != null or ($l | merged_stage)))
       | "issue #\(.number)"),
    (.data.repository.pullRequests.nodes[]
       | select(.baseRefName as $b | $stages | index($b) != null)
       | "pull request #\(.number)") ]
  | .[]' <<<"$data")"
count="$(printf '%s' "$in_flight" | grep -c . || true)"

age="$(activity_age "${ACTIVE_AT:-}" "$now")"
if [ "$count" -gt 0 ]; then
  target=active
elif [ -z "$age" ]; then
  # Never marked: count from now, so a repository is not put to sleep on its first belt.
  target=active
elif [ "$age" -ge "$dormant_after" ]; then
  target=dormant
elif [ "$age" -ge "$quiet_after" ]; then
  target=quiet
else
  target=active
fi

written=false
if [ "$target" = active ]; then
  # Work in flight keeps the time fresh, at most once an hour; an idle active repository keeps
  # the time it was last active, which is what the quiet clock counts from.
  if [ "$state" != active ] || [ -z "$age" ] || { [ "$count" -gt 0 ] && [ "$age" -ge 3600 ]; }; then
    activity_write active "$(activity_iso "$now")"
    written=true
  fi
  if [ "$state" != active ]; then
    first="${in_flight%%$'\n'*}"
    activity_record acted "-" woken "Woken from ${state}: ${count} item(s) in flight, the first ${first}."
  fi
elif [ "$target" != "$state" ]; then
  activity_write "$target" "${ACTIVE_AT}"
  written=true
  activity_record acted "-" "$target" "Nothing in flight for $((age / 3600))h; set ${target}."
fi

note="nothing written"
if [ "$written" = true ]; then note="written"; fi
echo "activity: ${target} (was ${state}); ${count} item(s) in flight; ${note}."
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  printf 'state=%s\nin-flight=%s\nwritten=%s\n' "$target" "$count" "$written" >>"$GITHUB_OUTPUT"
fi
