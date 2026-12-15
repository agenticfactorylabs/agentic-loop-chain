#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/forge/switch-to-pr-branch/switch-to-pr-branch.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Put an agent's workspace on the pull request branch it will push to.
#
# gh-aw checks out the router's ref. Its own "Checkout PR branch" step runs only when the event
# carries a pull request, which a router dispatch does not, so the agent would start on main.
# apply-agent-output fast-forwards origin/<branch> to the bundle tip and refuses anything else,
# and gh-aw builds that bundle from what the agent committed on top of the checkout; both need
# the agent to start on the branch it pushes to. The merge gate had this step; apply-review did
# not, and every dispatched apply-review (the belt's restart, I-86) started on main and could not
# push (incident I-90, Software Factory Manager #763, 09/12/2026).
#
# A persistent runner's workspace can be a blob-less partial clone a sparse checkout left behind
# (incident I-72): switching branches then fetches the missing blobs, and gh-aw has already
# removed the checkout's credentials, so the switch died with "could not read Username". This
# script's git alone gets the run's token, masked and never written to disk.
#
# The agent may have to merge the base in (a conflict the gate or a change request names), and a
# merge reads every file both sides changed. In a blob-less partial clone those blobs are missing,
# and with credentials gone the agent cannot fetch them: apply-review on Software Factory Manager
# #763 saw `origin/dev` as a ref and could not read one file of it (incident I-92, 09/12/2026).
# So while this script still has the token, the workspace stops being a partial clone and holds
# the pull request branch and its base in full.
#
# Environment: GH_TOKEN, REPO, PR.

set -euo pipefail
basic="$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')"
echo "::add-mask::$basic"
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="http.https://github.com/.extraheader" GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $basic"
read -r branch base < <(gh pr view "$PR" --repo "$REPO" --json headRefName,baseRefName --jq '"\(.headRefName) \(.baseRefName)"')
if [ "$(git config --get remote.origin.promisor || true)" = true ]; then
  git config --unset-all remote.origin.promisor || true
  git config --unset-all remote.origin.partialclonefilter || true
  git fetch --quiet --refetch origin "$branch" "$base"
else
  git fetch --quiet origin "$branch" "$base"
fi
# -C: a persistent runner may hold a stale copy of the branch; start at the pull request head.
git switch -C "$branch" --track "origin/$branch"
echo "On $(git branch --show-current) at $(git rev-parse --short HEAD)"
