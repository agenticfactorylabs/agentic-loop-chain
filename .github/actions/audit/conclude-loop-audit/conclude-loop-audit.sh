#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/audit/conclude-loop-audit/conclude-loop-audit.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The loop-health audit's conclusion (feature 015 FR-022, FR-023, contracts/loop-health.md
# "Reports"). The agent filed at most two reports, each finding a `### ` section naming its
# fingerprint in a `Fingerprint: <id>` line, to which this adds the `<!-- loop-health-fingerprint:
# <id> -->` marker gh-aw would not let the agent write (finding-id.sh). The collector has read the history again with those
# reports left out (EXCLUDE_REPORTS), so FACTS says what was known before this run. Deterministic:
#
#   - a finding already in an open report is not filed twice: its section is dropped, and the
#     open report gets a comment with the new count;
#   - a finding in a closed report stays, and says "Regression of #N";
#   - a run the weekly backstop started (TRIGGER_KIND=scheduled) keeps only findings whose count
#     in the window reached TREND_THRESHOLD (FR-022);
#   - a report left with no finding is emptied of its markers and closed, so a fingerprint is
#     never "known" from a report nobody filed;
#   - the rest are labelled: the maintainers' report ("Loop defect: ...") DEFECT_LABEL and
#     HEALTH_LABEL, the repository's report AUDIT_LABEL, HEALTH_LABEL and REFINE_LABEL.
#
# It writes only the reports this run filed and comments on reports; it never touches a run.
# Reads: REPO, GH_TOKEN, FACTS, REPORTS (the numbers this run filed, space-separated, from
# find-reports.sh),
# TRIGGER_KIND, TREND_THRESHOLD, HEALTH_LABEL, DEFECT_LABEL, AUDIT_LABEL, REFINE_LABEL, RUN_URL.
# Writes outcome=, reason=, filed= and dropped= to GITHUB_OUTPUT.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/markers/markers.sh"
# shellcheck source=SCRIPTDIR/finding-id.sh
source "$(dirname "${BASH_SOURCE[0]}")/finding-id.sh"

: "${REPO:?REPO is required}" "${FACTS:?FACTS is required}"
out="${GITHUB_OUTPUT:-/dev/null}"
threshold="${TREND_THRESHOLD:-5}"
case "$threshold" in '' | *[!0-9]*) threshold=5 ;; esac
scheduled=false
[ "${TRIGGER_KIND:-}" = scheduled ] && scheduled=true
run_url="${RUN_URL:-this run}"

reports="${REPORTS:-}"
filed=0
dropped=0
for number in $reports; do
  issue="$(gh api "repos/${REPO}/issues/${number}")"
  title="$(jq -r '.title // ""' <<<"$issue")"
  body="$(jq -r '.body // ""' <<<"$issue" | tr -d '\r')"

  # Each section with the decision on it: keep, drop for a known-open report, drop under the
  # backstop's threshold; and a regression note for a known-closed one.
  plan="$(jq -n --arg body "$body" --slurpfile facts "$FACTS" --argjson scheduled "$scheduled" \
    --argjson threshold "$threshold" "${MARKERS_JQ}${FINDING_JQ}"'
    ($facts[0].fingerprints.items // [] | map({key: .id, value: .}) | from_entries) as $known
    | [$body | split("\n") | foreach .[] as $line ({n: 0, line: null};
        .n += (if ($line | startswith("### ")) then 1 else 0 end) | .line = $line; {n, line})]
    | group_by(.n)
    | map((map(.line) | join("\n")) as $written
        | ($written | finding_id) as $id
        # The marker the agent could not write, under the heading, so the report is known later.
        | (if $id != null and ([$written | marker_values("loop-health-fingerprint")] | length) == 0
           then ($written | split("\n")) as $lines
             | ([$lines[0], "<!-- loop-health-fingerprint: " + $id + " -->"] + $lines[1:]) | join("\n")
           else $written end) as $text
        | ($known[$id // ""] // null) as $fact
        | {text: $text, id: $id, count: ($fact.count // 0), seen: ($fact.seen // "new"),
           drop: (if $id == null then null
                  elif (($fact.seen // "") | startswith("known-open #")) then "known-open"
                  elif $scheduled and (($fact.count // 0) < $threshold) then "below-threshold"
                  else null end)})')"

  # Comments on the open reports that already hold a finding.
  while IFS=$'\t' read -r open_number id count; do
    [ -n "$open_number" ] || continue
    gh api -X POST "repos/${REPO}/issues/${open_number}/comments" \
      -f body="Seen again: fingerprint \`${id}\` came back ${count} time(s) in the window (${run_url}). Not filed again." >/dev/null
    echo "conclude: ${id} is already in #${open_number}; commented the count instead of filing it."
  done < <(jq -r '.[] | select(.drop == "known-open") | [(.seen | ltrimstr("known-open #")), .id, (.count | tostring)] | @tsv' <<<"$plan")

  kept="$(jq '[.[] | select(.id != null and .drop == null)] | length' <<<"$plan")"
  gone="$(jq '[.[] | select(.drop != null)] | length' <<<"$plan")"
  dropped=$((dropped + gone))

  if [ "$kept" -eq 0 ]; then
    # Nothing left to file: no marker may stay, or the collector would take it for a report.
    note="Every finding this run reported is already tracked, or under the weekly backstop's threshold of ${threshold}; nothing new was filed (${run_url})."
    closed_as=not_planned
    gh api -X PATCH "repos/${REPO}/issues/${number}" -f body="$note" -f state=closed -f state_reason="$closed_as" >/dev/null
    echo "conclude: #${number} held nothing new; emptied and closed."
    continue
  fi

  new_body="$(jq -r '[.[] | select(.drop == null)
    | ("Regression of #" + (.seen | ltrimstr("known-closed #")) + ".") as $regression
    | if (.seen | startswith("known-closed #")) and ((.text | contains($regression)) | not)
      then .text + "\n\n" + $regression
      else .text end] | join("\n")' <<<"$plan")"
  if [ "$gone" -gt 0 ] || [ "$new_body" != "$body" ]; then
    gh api -X PATCH "repos/${REPO}/issues/${number}" -f body="$new_body" >/dev/null
  fi
  if [[ "$title" == "Loop defect"* ]]; then
    labels=("${DEFECT_LABEL:-loop-defect}" "${HEALTH_LABEL:-loop-health}")
  else
    labels=("${AUDIT_LABEL:-audit}" "${HEALTH_LABEL:-loop-health}" "${REFINE_LABEL:-refine}")
  fi
  label_args=()
  for label in "${labels[@]}"; do label_args+=(-f "labels[]=${label}"); done
  gh api -X POST "repos/${REPO}/issues/${number}/labels" "${label_args[@]}" >/dev/null
  filed=$((filed + 1))
  echo "conclude: #${number} filed with ${kept} finding(s), labelled ${labels[*]}."
done

# Nothing filed: everything was already tracked, or under the backstop's threshold.
if [ "$filed" -gt 0 ]; then
  printf 'outcome=acted\nreason=acted\n' >>"$out"
else
  printf 'outcome=no-action\nreason=loop-audit-not-warranted\n' >>"$out"
fi
printf 'filed=%s\ndropped=%s\n' "$filed" "$dropped" >>"$out"
