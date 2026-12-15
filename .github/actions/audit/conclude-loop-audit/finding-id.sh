#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/audit/conclude-loop-audit/finding-id.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Which fingerprint a loop-health finding names (feature 015 FR-023). gh-aw removes every HTML
# comment from what an agent writes, in its prompt and in the issue it files (`removeXmlComments`,
# gh-aw v1.4.8), so the agent cannot write the `<!-- loop-health-fingerprint: <id> -->` marker: it
# writes a visible `Fingerprint: <id>` line, and the conclusion, writing as the App, adds the marker
# the collector and the operations job read (live check T040, 12/12/2026). A section that already
# carries the marker keeps it. Both are read outside fenced code only (markers.sh).
#
# Usage: source markers.sh, then this file; compose FINDING_JQ into a filter after MARKERS_JQ.
#   finding_id    on a section's text: the fingerprint it names, or null
#   has_finding   on a body: true when any section names a fingerprint
# shellcheck disable=SC2016,SC2034 # jq variables, not shell ones; used by the scripts that source this file
FINDING_JQ='
def finding_named: [markers_lines | capture("^ {0,3}Fingerprint: `?(?<v>[A-Za-z0-9-]+)`?[ \\t]*$")? | .v] | first;
def finding_id: ([marker_values("loop-health-fingerprint")] | first) // finding_named;
def has_finding: ([marker_values("loop-health-fingerprint")] | length > 0) or (finding_named != null);
'
