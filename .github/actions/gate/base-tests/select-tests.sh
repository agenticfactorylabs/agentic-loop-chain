#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/gate/base-tests/select-tests.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Which tests a bot pull request adds or changes, so the gate can run them on the base without the
# change (feature 016 US2, FR-010 to FR-012). A test the agent wrote that already passes there
# proves nothing about the change. Deterministic: the selection is read from the comparison the
# protected-file check already fetched, never from the model (Principle III).
#
# Environment:
#   COMPARE_FILE        the compare endpoint's answer ({ "files": [...] }) or the pull request's
#                       own file list ([...]), as list-protected-changes.sh wrote it
#   PROMOTION           `true` for a promotion pull request
#   ISSUE               the issue the pull request is for; empty for a dependency update and every
#                       pull request a person must merge
#   TEST_FILES          extended regular expression for a test file, composed from the packs
#   DOCS_PATTERN        extended regular expression for a documentation path
#   BASE_TEST_PROJECTS  JSON list of { path, install?, testFile? }, projected from the profile
# Outputs:
#   skip      why nothing runs (promotion, no-issue, unread, docs-only, no-tests); empty otherwise
#   selected  JSON list of { file, project } on one line, project being the owning path ("" for
#             the root) or null when no project owns the file
#   count     how many test files were selected

set -euo pipefail

out="${GITHUB_OUTPUT:-/dev/stdout}"
skip() {
  {
    echo "skip=$1"
    echo "selected=[]"
    echo "count=0"
  } >>"$out"
  echo "The base check does not run: $2"
  exit 0
}

[ "${PROMOTION:-}" = true ] && skip promotion "a promotion carries changes the gate has already assessed."
[ -n "${ISSUE:-}" ] || skip no-issue "the pull request is for no issue (a dependency update, or one a person merges)."

compare_file="${COMPARE_FILE:-}"
if [ -z "$compare_file" ] || ! [ -s "$compare_file" ] ||
  ! jq -e 'type == "array" or (type == "object" and (.files | type) == "array")' "$compare_file" >/dev/null 2>&1; then
  skip unread "the pull request's changed files could not be read; the test-integrity check reports it."
fi

files_of='(if type == "array" then . else .files end)'
changed="$(jq -r "$files_of | .[].filename" "$compare_file")"
[ -n "$changed" ] || skip no-tests "the pull request changes no file."

docs="${DOCS_PATTERN:-}"
if [ -n "$docs" ] && [ -z "$(printf '%s\n' "$changed" | grep -vE -- "$docs" || true)" ]; then
  skip docs-only "every changed file is documentation."
fi

tests="${TEST_FILES:-}"
[ -n "$tests" ] || skip no-tests "no declared stack pack says what a test file is."

# Added or modified, and a rename or copy only when its content changed too: a test moved as it
# was is not a new test. A deleted test is the test-integrity check's, not this one's.
candidates="$(jq -r "$files_of | .[]
  | select(.status == \"added\" or .status == \"modified\" or .status == \"changed\"
      or ((.status == \"renamed\" or .status == \"copied\") and ((.changes // 0) > 0)))
  | .filename" "$compare_file")"
selected_files="$(printf '%s\n' "$candidates" | grep -E -- "$tests" || true)"
[ -n "$selected_files" ] || skip no-tests "the pull request adds or changes no test."

# Each file goes to the project with the longest path that holds it; "." is the root, which holds
# every file. A file no project holds is kept with a null project, so it is reported, not dropped.
selected="$(printf '%s\n' "$selected_files" | jq -R -s -c --argjson projects "${BASE_TEST_PROJECTS:-[]}" '
  ($projects | map(.path // "." | sub("^\\./"; "") | sub("/+$"; "") | if . == "." then "" else . end)) as $paths
  | split("\n") | map(select(length > 0))
  | map(. as $file | {
      file: $file,
      project: ([$paths[] as $path | select($path == "" or ($file | startswith($path + "/"))) | $path] | max_by(length))
    })')"
count="$(jq 'length' <<<"$selected")"

{
  echo "skip="
  echo "selected=$selected"
  echo "count=$count"
} >>"$out"
echo "Selected $count test file(s) to run on the base:"
printf '%s\n' "$selected_files"
