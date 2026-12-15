#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/gate/base-tests/run-base-tests.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Run each selected test file on the base without the change (feature 016 US2, FR-010 to FR-013).
# The working tree is moved to the base branch's tip and only the selected test files are taken
# from the head, so every non-test file is the base's. A test that passes there does not test the
# change; one that fails there (to build or to pass) does.
#
# Each file runs alone, through its project's `testFile` command from the stack packs (Principle
# V): `{file}` is the file's path in its project, `{dir}` its directory there (`.` at the top) and
# `{class}` its name without the extension. The value is shell-quoted, so a file name is never read
# as a command.
#
# Environment:
#   WORKDIR             a checkout of the head with history (fetch-depth 0), credentials not kept
#   BASE                the base branch
#   HEAD_SHA            the head the gate assesses
#   SELECTED            select-tests.sh's JSON list of { file, project }
#   BASE_TEST_PROJECTS  JSON list of { path, install?, testFile? }
#   TEST_TIMEOUT        seconds one test file may run; 600 when empty
# Outputs:
#   result   proved (every file failed on the base), passes-on-base (at least one passed) or
#            undecided (the checkout, an install or a run could not say)
#   tests    one line per file: `<file>: fails`, `<file>: passes` or `<file>: undecided (<why>)`
#   passing  the files that passed on the base, one per line
#   base     the base commit the files ran on
#   message  one sentence for the person or the gate's assessment

set -euo pipefail

out="${GITHUB_OUTPUT:-/dev/stdout}"
workdir="${WORKDIR:?WORKDIR is required}"
base="${BASE:?BASE is required}"
timeout_seconds="${TEST_TIMEOUT:-600}"
[ -n "$timeout_seconds" ] || timeout_seconds=600
projects="${BASE_TEST_PROJECTS:-[]}"
selected="${SELECTED:-[]}"
logs="${RUNNER_TEMP:-/tmp}/base-tests"
mkdir -p "$logs"

multi() {
  {
    echo "$1<<BASE_TESTS_EOF"
    printf '%s\n' "$2"
    echo BASE_TESTS_EOF
  } >>"$out"
}

finish() {
  local result="$1" message="$2" tests="$3" passing="$4" commit="$5"
  {
    echo "result=$result"
    echo "base=$commit"
    echo "message=$message"
  } >>"$out"
  multi tests "$tests"
  multi passing "$passing"
  echo "$message"
  [ -z "$tests" ] || printf '%s\n' "$tests"
  exit 0
}

mapfile -t files < <(jq -r '.[].file' <<<"$selected")
[ "${#files[@]}" -gt 0 ] || finish proved "No test file was selected." "" "" ""

undecided_all() {
  local why="$1" lines="" file
  for file in "${files[@]}"; do lines+="$file: undecided ($why)"$'\n'; done
  finish undecided "The base check could not run: $why." "${lines%$'\n'}" "" "${base_sha:-}"
}

base_sha=""
if ! base_sha="$(git -C "$workdir" rev-parse --verify -q "origin/$base^{commit}")"; then
  undecided_all "the base branch $base is not in the checkout"
fi
if ! git -C "$workdir" checkout -q --detach "$base_sha" 2>"$logs/checkout.log"; then
  cat "$logs/checkout.log"
  undecided_all "the base commit could not be checked out"
fi
if ! git -C "$workdir" checkout -q "$HEAD_SHA" -- "${files[@]}" 2>"$logs/overlay.log"; then
  cat "$logs/overlay.log"
  undecided_all "the test files could not be taken from the head"
fi

project_field() { jq -r --arg path "$1" --arg field "$2" '
  map(select((.path // "." | sub("^\\./"; "") | sub("/+$"; "") | if . == "." then "" else . end) == $path))
  | (.[0][$field] // "")' <<<"$projects"; }

# Install once per project that owns a selected file. A project whose install fails cannot say
# anything about its tests. Keyed by "/<path>", because the root project's path is empty.
declare -A install_failed=()
mapfile -t owners < <(jq -r '[.[].project | select(. != null)] | unique | .[]' <<<"$selected")
for project in "${owners[@]}"; do
  install="$(project_field "$project" install)"
  [ -n "$install" ] || continue
  echo "Installing ${project:-the root project}: $install"
  if ! (cd "$workdir/${project:-.}" && timeout "$timeout_seconds" bash -c "$install") >"$logs/install.log" 2>&1; then
    tail -n 40 "$logs/install.log"
    install_failed["/$project"]=1
  fi
done

lines=""
passing=""
passes=0
undecided=0
for index in "${!files[@]}"; do
  file="${files[$index]}"
  owner="$(jq -c --argjson i "$index" '.[$i].project' <<<"$selected")"
  project="$(jq -r <<<"$owner")"
  why=""
  if [ "$owner" = null ]; then
    why="no project holds it"
  elif [ -n "${install_failed["/$project"]:-}" ]; then
    why="its project's install failed"
  fi
  template=""
  [ -n "$why" ] || template="$(project_field "$project" testFile)"
  [ -n "$why" ] || [ -n "$template" ] || why="its project has no testFile command"
  if [ -n "$why" ]; then
    lines+="$file: undecided ($why)"$'\n'
    undecided=$((undecided + 1))
    continue
  fi

  relative="${file#"$project"/}"
  [ -n "$project" ] || relative="$file"
  directory="$(dirname "$relative")"
  name="$(basename "$relative")"
  class="${name%.*}"
  command="${template//\{file\}/$(printf '%q' "$relative")}"
  command="${command//\{dir\}/$(printf '%q' "$directory")}"
  command="${command//\{class\}/$(printf '%q' "$class")}"

  echo "::group::$file on the base: $command"
  set +e
  (cd "$workdir/${project:-.}" && timeout "$timeout_seconds" bash -c "$command") >"$logs/test.log" 2>&1
  status=$?
  set -e
  tail -n 60 "$logs/test.log"
  echo "::endgroup::"
  case "$status" in
    0)
      lines+="$file: passes"$'\n'
      passing+="$file"$'\n'
      passes=$((passes + 1))
      ;;
    124)
      lines+="$file: undecided (it ran past ${timeout_seconds}s)"$'\n'
      undecided=$((undecided + 1))
      ;;
    *) lines+="$file: fails"$'\n' ;;
  esac
done

lines="${lines%$'\n'}"
passing="${passing%$'\n'}"
short="${base_sha:0:12}"
if [ "$passes" -gt 0 ]; then
  finish passes-on-base "$passes new or changed test file(s) pass on the base $short without this change, so they do not test it." "$lines" "$passing" "$base_sha"
elif [ "$undecided" -gt 0 ]; then
  finish undecided "The base check could not decide $undecided test file(s) on the base $short; a person checks that the tests test the change." "$lines" "" "$base_sha"
fi
finish proved "Every new or changed test file fails on the base $short without this change." "$lines" "" "$base_sha"
