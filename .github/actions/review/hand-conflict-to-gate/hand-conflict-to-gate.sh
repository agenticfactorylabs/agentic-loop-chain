#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/review/hand-conflict-to-gate/hand-conflict-to-gate.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# After apply-review pushes, a head that conflicts with its base goes to the merge gate, because
# nothing else will send it there (incident I-104).
#
# The gate starts on a CI run, and the forge runs no CI for a pull request that conflicts with its
# base. So a base that moved while apply-review worked -- it merged the base it fetched, and the
# base had moved on by the push -- left a conflicting head with no CI run and no gate: Software
# Factory Manager #977 (10/12/2026) sat for forty minutes after apply-review resolved one
# conflict, because a pull request merged into `dev` three minutes earlier made another. The gate,
# given the conflict, asks for it to be resolved (I-98, I-101), or hands it to a person at the
# round cap; either way somebody acts on it.
#
# Reads REPO, PR, GH_TOKEN (the App's: a dispatch with the workflow token starts nothing),
# DEFAULT_BRANCH; MERGEABLE_POLLS and MERGEABLE_POLL_SECONDS (lib/mergeable). SETTLE_SECONDS
# (default 15) is the wait before the first read, so GitHub computes the pushed head.
set -euo pipefail

: "${REPO:?hand-conflict-to-gate: REPO is required}"
: "${PR:?hand-conflict-to-gate: PR is required}"

# shellcheck source=SCRIPTDIR/../../lib/mergeable/mergeable.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/mergeable/mergeable.sh"
# shellcheck source=SCRIPTDIR/../../lib/router-dispatch/router-dispatch.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/router-dispatch/router-dispatch.sh"

sleep "${SETTLE_SECONDS:-15}"
state="$(mergeable_state "$PR")"
if [ "$state" != CONFLICTING ]; then
  echo "PR #${PR} is ${state} after the push; CI starts the gate as usual."
  exit 0
fi

echo "::notice::PR #${PR} conflicts with its base after the push, so no CI will run on it; handing it to the merge gate (I-104)."
DEFAULT_BRANCH="${DEFAULT_BRANCH:-main}" dispatch_route merge-gate "pr-number=${PR}"
