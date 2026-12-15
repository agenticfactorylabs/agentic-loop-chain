#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/gate/merge-gate/decide-person-review.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# A protected file, a test-integrity finding (007 X06), a high change reach (009 FR-005) or a
# code-rules finding (009 FR-006) hands the pull request to a person, and so does a base check
# that could not decide whether the new tests test the change (016 FR-014). Each reason is one
# line of what the person is told.
#
# Environment: PROTECTED, FINDINGS, REACH_SIGNALS, CODE_RULES, BASE_TESTS (each one per line, may
# be empty),
# REACH_HIGH (`true` for a high reach; anything else is not).
# BASE_TESTS_RESULT is the base check's result, passed through as `base_tests` so the jobs after
# this one can read it whether or not the check is installed (empty when it is not).
# Outputs: requires_review, files (the reasons, one per line), base_tests.

set -euo pipefail
echo "base_tests=${BASE_TESTS_RESULT:-}" >> "$GITHUB_OUTPUT"
reach=""
[ "${REACH_HIGH:-}" = true ] && reach="${REACH_SIGNALS:-change reach: high}"
listed=$(printf '%s\n' "${PROTECTED:-}" "${FINDINGS:-}" "$reach" "${CODE_RULES:-}" "${BASE_TESTS:-}" | grep -v '^$' || true)
if [ -n "$listed" ]; then
  echo "requires_review=true" >> "$GITHUB_OUTPUT"
  {
    echo 'files<<EOF'
    printf '%s\n' "$listed"
    echo EOF
  } >> "$GITHUB_OUTPUT"
else
  echo "requires_review=false" >> "$GITHUB_OUTPUT"
  echo "files=" >> "$GITHUB_OUTPUT"
fi
