#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/implement/recover-stale-patch/recover-stale-patch.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Publishes implement's change, with the App, from its conclude job (007 T215, FR-130). Implement is
# staged, as apply-review and the merge gate are: gh-aw only previews the agent's
# create_pull_request, and this script is the one thing that writes it. Unstaged, gh-aw pushed the
# branch with the workflow token, whose CI waits for an approval no event asks for, and a branch
# point that moved under the run left a patch that no longer applied, so the work went with the run
# (feature 009 FR-017, which this script answered alone until 03/12/2026).
#
# The agent's change is in the run's agent artefact: a git bundle (`aw-*.bundle`, gh-aw v1.3.1's
# default patch format) or a format-patch (`aw-*.patch`, under `patch-format: am`). On an unmoved
# branch point it fast-forwards; on a moved one its commits are replayed three-way onto the branch
# point as it is now, which resolves a move that touches other lines. A real conflict is aborted and
# nothing is pushed: an agent job never rewrites history, and this job writes only a new branch of
# this run's own (Principle III, VI). The first conflict on an issue starts implement again from the
# branch point as it is now, which is what a person was asked to do every time; a second goes to a
# person (incident I-96, Software Factory Manager #899 and #908, 09/12/2026: both parked for a person
# because dev moved under them, and each was implemented again by hand).
#
# Skips when the agent asked for no pull request, or when a branch under this run's prefix was
# pushed already: the open-pushed-change sweep opens that one (FR-016). Fails, publishing nothing,
# when the agent asked for a pull request and the artefact holds no change.
#
# Environment: GH_TOKEN (the App's), REPO, GITHUB_SERVER_URL, GITHUB_REPOSITORY, ISSUE_NUMBER,
# RUN_URL, OUTPUT_FILE (the agent's agent_output.json), PATCH_DIR (where the agent artefact was
# downloaded), BRANCH (the branch to write, already through guard-branch-write), PUSHED_PREFIX (this
# run's branch prefix), BRANCH_POINT, BASE_BRANCH, TITLE_PREFIX, WORKING_LABEL, IMPLEMENT_LABEL,
# REVIEW_LABEL, DEFAULT_BRANCH (the router's ref), GITHUB_RUN_ID; REMOTE_URL for tests.
# Outputs: result (none, pushed, opened or conflict), pr.

set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
. "$here/../../lib/markers/markers.sh"
# shellcheck source=SCRIPTDIR/../../lib/router-dispatch/router-dispatch.sh
. "$here/../../lib/router-dispatch/router-dispatch.sh"
# shellcheck source=SCRIPTDIR/../../lib/git-auth/app-git-auth.sh
. "$here/../../lib/git-auth/app-git-auth.sh"
out="${GITHUB_OUTPUT:-/dev/stdout}"
finish() {
  echo "result=$1" >>"$out"
  echo "pr=${2:-}" >>"$out"
  exit 0
}
refuse() {
  echo "::error::$1"
  exit 1
}

item=""
if [ -n "${OUTPUT_FILE:-}" ] && [ -f "$OUTPUT_FILE" ]; then
  item="$(jq -c '[.items[]? | select(.type == "create_pull_request")][0] // empty' "$OUTPUT_FILE")"
fi
if [ -z "$item" ]; then
  echo "The agent asked for no pull request; there is nothing to publish."
  finish none
fi

bundle="$(find "${PATCH_DIR:-agent-artifact}" -type f -name 'aw-*.bundle' 2>/dev/null | sort | awk 'NR <= 1')"
patch="$(find "${PATCH_DIR:-agent-artifact}" -type f -name 'aw-*.patch' -size +0 2>/dev/null | sort | awk 'NR <= 1')"
[ -n "$bundle" ] || [ -n "$patch" ] ||
  refuse "#${ISSUE_NUMBER}: the agent asked for a pull request and its run's artefact holds no change (no aw-*.bundle, no aw-*.patch). Nothing was published."

app_git_auth
if [ -n "$(git ls-remote --heads origin "${PUSHED_PREFIX}*" 2>/dev/null || true)" ]; then
  echo "A branch under ${PUSHED_PREFIX} was pushed already; the open-pushed-change sweep opens its pull request."
  finish pushed
fi

git fetch --quiet origin "+refs/heads/${BRANCH_POINT}:refs/remotes/origin/${BRANCH_POINT}"
git switch --quiet -C "$BRANCH" "origin/${BRANCH_POINT}"
start="$(git rev-parse HEAD)"
conflict=false
if [ -n "$bundle" ]; then
  git bundle verify "$bundle" >/dev/null 2>&1 || refuse "The agent's bundle does not verify against ${BRANCH_POINT}: ${bundle}."
  mapfile -t heads < <(git bundle list-heads "$bundle")
  [ "${#heads[@]}" -eq 1 ] || refuse "The agent's bundle exposes ${#heads[@]} refs; it must expose exactly one."
  read -r tip ref <<<"${heads[0]}"
  git fetch --quiet --no-tags "$bundle" "$ref"
  [ "$(git rev-parse FETCH_HEAD)" = "$tip" ] || refuse "The bundle's commit is not the one it lists."
  if git merge-base --is-ancestor HEAD "$tip"; then
    git merge --quiet --ff-only "$tip"
  elif [ -n "$(git rev-list --merges "HEAD..${tip}")" ]; then
    # A merge commit cannot be replayed; what it resolved would be lost, so a person decides.
    conflict=true
  else
    mapfile -t commits < <(git rev-list --reverse "HEAD..${tip}")
    if [ "${#commits[@]}" -gt 0 ] && ! git cherry-pick "${commits[@]}" >/dev/null 2>&1; then
      git cherry-pick --abort >/dev/null 2>&1 || true
      conflict=true
    fi
  fi
elif ! git am --3way --quiet "$patch"; then
  git am --abort >/dev/null 2>&1 || true
  conflict=true
fi

if [ "$conflict" = true ]; then
  # How many conflicts the App has said on this issue before this one. Unreadable counts as one, so
  # a forge error never loops an issue.
  earlier="$(gh api --paginate "repos/${REPO}/issues/${ISSUE_NUMBER}/comments?per_page=100" 2>/dev/null |
    jq -s "${MARKERS_JQ} [add // [] | .[] | select(.user.type == \"Bot\") | select(.body | marker_present(\"implement-patch-conflict\"))] | length" 2>/dev/null || true)"
  case "$earlier" in '' | *[!0-9]*) earlier=1 ;; esac
  if [ "$earlier" -eq 0 ]; then
    echo "The change does not apply to ${BRANCH_POINT} as it is now, even three-way; implementing #${ISSUE_NUMBER} again from ${BRANCH_POINT} as it is now (I-96)."
    gh issue comment "$ISSUE_NUMBER" --repo "$REPO" --body "<!-- implement-patch-conflict -->
The implementing run finished its change, but it could not be published: \`${BRANCH_POINT}\` moved while it ran, and the change conflicts with what landed there. Nothing was pushed. Implement has been started again from \`${BRANCH_POINT}\` as it is now; a second conflict goes to a person.
[View this workflow run](${RUN_URL})" >/dev/null 2>&1 || echo "::warning::#${ISSUE_NUMBER}: could not say why it starts again."
    gh issue edit "$ISSUE_NUMBER" --repo "$REPO" --remove-label "$WORKING_LABEL" >/dev/null 2>&1 ||
      echo "::warning::#${ISSUE_NUMBER}: could not take ${WORKING_LABEL} off."
    [ -n "${DEFAULT_BRANCH:-}" ] || DEFAULT_BRANCH="$(gh repo view "$REPO" --json defaultBranchRef --jq '.defaultBranchRef.name' 2>/dev/null || true)"
    # retry-of names this run, still in progress, so the router does not take it for a duplicate.
    DEFAULT_BRANCH="${DEFAULT_BRANCH:-main}" dispatch_route implement "issue-number=${ISSUE_NUMBER}" "retry-of=${GITHUB_RUN_ID:-}" ||
      echo "::warning::#${ISSUE_NUMBER}: implement could not be started again; it keeps ${IMPLEMENT_LABEL}, so the belt's orphan sweep starts it."
    finish conflict
  fi
  echo "The change does not apply to ${BRANCH_POINT} as it is now, even three-way, for the second time; handing it to a person."
  gh issue comment "$ISSUE_NUMBER" --repo "$REPO" --body "<!-- implement-patch-conflict -->
The implementing run finished its change, but it could not be published: \`${BRANCH_POINT}\` moved while it ran, and the change conflicts with what landed there. Nothing was pushed. The change is in the run's agent artefact (\`aw-*.bundle\` or \`aw-*.patch\`); apply it by hand, or add \`${IMPLEMENT_LABEL}\` again to implement the issue afresh.
[View this workflow run](${RUN_URL})" >/dev/null 2>&1 || echo "::warning::#${ISSUE_NUMBER}: could not say why; the review label still hands it over."
  gh issue edit "$ISSUE_NUMBER" --repo "$REPO" --add-label "$REVIEW_LABEL" \
    --remove-label "$WORKING_LABEL" --remove-label "$IMPLEMENT_LABEL" >/dev/null 2>&1 ||
    echo "::warning::#${ISSUE_NUMBER}: could not hand it to a person with ${REVIEW_LABEL}."
  finish conflict
fi
[ "$(git rev-parse HEAD)" != "$start" ] ||
  refuse "#${ISSUE_NUMBER}: the agent asked for a pull request and its change adds nothing to ${BRANCH_POINT}. Nothing was published."

# A new ref: the lease with no expected value refuses to overwrite one that appeared meanwhile.
git push --quiet --force-with-lease="refs/heads/${BRANCH}:" origin "HEAD:refs/heads/${BRANCH}"
title="$(jq -r '.title // ""' <<<"$item")"
[ -n "$title" ] || title="$(gh issue view "$ISSUE_NUMBER" --repo "$REPO" --json title --jq '.title' 2>/dev/null || echo "Implement #${ISSUE_NUMBER}")"
case "$title" in "${TITLE_PREFIX:-}"*) ;; *) title="${TITLE_PREFIX:-}${title}" ;; esac
body_file="$(mktemp)"
jq -r '.body // ""' <<<"$item" >"$body_file"
# A forge error on create is often transient, and the sweep that would open it instead waits half an
# hour for a run to finish (incident I-74: Manager #724 waited 30 minutes on one "Something went
# wrong"). So: a pull request the failed call opened anyway is used, and the create is tried three
# times before the sweep is left to it.
attempt=1
until url="$(gh pr create --repo "$REPO" --base "$BASE_BRANCH" --head "$BRANCH" --title "$title" --body-file "$body_file" 2>&1)"; do
  existing="$(gh pr list --repo "$REPO" --head "$BRANCH" --state open --json url --jq '.[0].url // ""' 2>/dev/null || true)"
  if [ -n "$existing" ]; then
    url="$existing"
    break
  fi
  if [ "$attempt" -ge 3 ]; then
    echo "::warning::The change is on ${BRANCH}, and its pull request could not be opened after ${attempt} attempts (${url}); the open-pushed-change sweep opens it."
    finish pushed
  fi
  echo "::warning::Opening the pull request failed (${url}); trying again."
  attempt=$((attempt + 1))
  sleep "${PR_RETRY_SECONDS:-15}"
done
pr="${url##*/}"
echo "Published the change onto ${BRANCH} and opened #${pr} against ${BASE_BRANCH}."
finish opened "$pr"
