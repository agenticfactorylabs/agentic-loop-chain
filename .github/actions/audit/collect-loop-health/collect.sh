#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/audit/collect-loop-health/collect.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The loop-health collector (feature 015 FR-019, FR-027, contracts/loop-health.md): reads the
# loop's own recent history from the forge, with no model, groups every problem into a
# fingerprint (route, job, step, reason) and says whether the facts warrant the loop-health
# audit's agent (FR-020). The belt runs it every time; the audit's worker runs it again before its
# agent, so the agent never re-derives a fact.
#
# What it reads, each read counted:
#   - the router's runs created in the window (one page per 100);
#   - for the newest MAX_RUNS that failed, were re-run, or ran an agent: the jobs of every attempt
#     (the step a failed job stopped on) and the run's outcome lines (its check suite's
#     annotations, one GraphQL read); the log of a failed job whose outcome line is not among the
#     annotations (an earlier attempt's, I-106);
#   - one GraphQL read of the forge state: open issues and recently updated pull requests with
#     their labels, label times and last comments, and the loop-health reports open and closed;
#   - the push runs (red CI on a stage branch) and the queued and running runs (work no runner
#     takes, idle lanes), one page each.
# Any read that fails makes the facts incomplete, and an incomplete collection never starts the
# agent (FR-027).
#
# Environment: REPO, GH_TOKEN, BOT_LOGIN; WINDOW_HOURS, MAX_RUNS, RECUR_AT; REVIEW_LABEL,
# WORK_LABELS (space- or comma-separated: the labels that make an issue runnable work), WORKING_LABEL,
# MERGED_STAGE_LABEL (the pattern, merged-{stage}), STAGE_BRANCHES (space- or comma-separated),
# HEALTH_LABEL; STATE_FILE (the state issue's body, lib/loop-state/read-state.sh); OUTPUT (the
# facts file); NOW (epoch seconds, for tests); EXCLUDE_REPORTS (report numbers whose markers
# do not count, space-separated: the audit's conclude step reads again after filing its own).
# Outputs: complete, start, why, fingerprints, seen-file (the loop-health-seen block's values).
#
# The markers it reads: on the state issue, one line per fingerprint ever seen,
#   <!-- loop-health-seen: <id> count=<n> last=<time> issue=<n|none> -->
# and on each report, one line per finding it holds,
#   <!-- loop-health-fingerprint: <id> -->
set -uo pipefail
# shellcheck source=SCRIPTDIR/../../lib/markers/markers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/markers/markers.sh"

: "${REPO:?REPO is required}"
now="${NOW:-$(date -u +%s)}"
window_hours="${WINDOW_HOURS:-24}"
max_runs="${MAX_RUNS:-30}"
recur_at="${RECUR_AT:-3}"
output="${OUTPUT:-/tmp/gh-aw/agent/loop-health.json}"
merged_stage="${MERGED_STAGE_LABEL:-}"
[ -n "$merged_stage" ] || merged_stage='merged-{stage}'
state_file="${STATE_FILE:-}"
# The heartbeat's limits (operations/heartbeat/loop-heartbeat.mjs: RED_HOURS, QUEUED_MINUTES,
# PERSON_MINUTES), so the collector raises the alarms the heartbeat would, from the same facts.
red_hours="${RED_HOURS:-2}"
queued_minutes="${QUEUED_MINUTES:-45}"
person_minutes="${PERSON_MINUTES:-30}"
# How long after the gate says it merged a pull request may stay unmerged before that is a problem.
merge_grace_minutes="${MERGE_GRACE_MINUTES:-10}"

iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
from="$(iso $((now - window_hours * 3600)))"
to="$(iso "$now")"
work="$(mktemp -d)"
# A job log carries terminal colour codes, and a recent gh refuses to print such a response
# without --allow-escape-sequences; an older gh has no such flag (incident I-17, and again on the
# first live loop-health run, 12/12/2026: every history read as incomplete, so no audit started).
log_flags=()
if gh api --help 2>&1 | grep -c -- '--allow-escape-sequences' >/dev/null; then log_flags=(--allow-escape-sequences); fi
rest=0
graphql=0
complete=true
missing=()

read_rest() { # read_rest <file> <path> [--paginate]
  local file="$1" path="$2"
  shift 2
  rest=$((rest + 1))
  if ! gh api "$@" "$path" >"$file" 2>"$work/err"; then
    complete=false
    missing+=("$path")
    echo "::warning::loop-health: could not read ${path}: $(head -c 300 "$work/err")"
    return 1
  fi
}

# A job cancelled before it started has no log, and its log answers 404: that is no outcome line
# to recover, not a read that failed (first scheduled loop audit on the Manager, 14/12/2026: five
# such jobs made every history incomplete, so the audit judged nothing).
read_log() { # read_log <file> <path> [flags]
  local file="$1" path="$2"
  shift 2
  rest=$((rest + 1))
  if gh api "$@" "$path" >"$file" 2>"$work/err"; then return 0; fi
  if grep -q 'HTTP 404' "$work/err"; then
    echo "loop-health: ${path} has no log (the job never ran or its log expired)."
    return 1
  fi
  complete=false
  missing+=("$path")
  echo "::warning::loop-health: could not read ${path}: $(head -c 300 "$work/err")"
  return 1
}

read_graphql() { # read_graphql <file> <query> [-F name=value ...]
  local file="$1" query="$2"
  shift 2
  graphql=$((graphql + 1))
  if ! gh api graphql -f query="$query" "$@" >"$file" 2>"$work/err"; then
    complete=false
    missing+=("graphql")
    echo "::warning::loop-health: a GraphQL read failed: $(head -c 300 "$work/err")"
    return 1
  fi
}

# 1. The router's runs in the window.
runs_file="$work/runs.json"
if read_rest "$work/runs.raw" "repos/${REPO}/actions/workflows/work-router.yml/runs?created=%3E%3D${from}&per_page=100" --paginate --jq '.workflow_runs[]'; then
  jq -s '[.[] | {id, title: (.display_title // .name), status, conclusion, attempt: (.run_attempt // 1),
    created: .created_at, updated: .updated_at, url: .html_url, branch: .head_branch, event, suite: .check_suite_node_id}]' \
    "$work/runs.raw" >"$runs_file"
else
  echo '[]' >"$runs_file"
fi

# The runs worth reading closely, newest first: failed or cancelled, re-run (an earlier attempt
# failed: I-106), or one that ran an agent, whose jobs can fail inside a green run.
jq -c --argjson max "$max_runs" '
  [.[] | select(.status == "completed")
       | select((.conclusion | IN("failure", "cancelled", "timed_out", "startup_failure"))
                or (.attempt > 1) or (.title | startswith("Working (")))]
  | sort_by(.created) | reverse | .[:$max][]' "$runs_file" >"$work/candidates.jsonl"

# shellcheck disable=SC2016 # GraphQL variables, not shell ones
SUITE_QUERY='query($id: ID!) { node(id: $id) { ... on CheckSuite {
  checkRuns(first: 60) { nodes { databaseId name conclusion
    annotations(first: 50) { nodes { annotationLevel message } } } } } } }'

: >"$work/jobs.jsonl"
: >"$work/lines.jsonl"
while IFS= read -r run; do
  [ -n "$run" ] || continue
  id="$(jq -r '.id' <<<"$run")"
  suite="$(jq -r '.suite // empty' <<<"$run")"
  # Every attempt's jobs: a re-run's first attempt is where the failure was.
  if read_rest "$work/jobs.raw" "repos/${REPO}/actions/runs/${id}/jobs?filter=all&per_page=100"; then
    jq -c --argjson run "$run" '.jobs[]? | {run: $run.id, runTitle: $run.title, runUrl: $run.url, id, name, conclusion,
      completed: .completed_at, ran: ((.steps // []) | length > 0), step: ([(.steps // [])[] | select(.conclusion == "failure")][0].name
        // [(.steps // [])[] | select(.conclusion != null and (.conclusion | IN("success", "skipped") | not))][0].name // null)}' \
      "$work/jobs.raw" >>"$work/jobs.jsonl"
  fi
  # The run's outcome lines, from its check suite's annotations.
  if [ -n "$suite" ] && read_graphql "$work/suite.json" "$SUITE_QUERY" -F id="$suite"; then
    jq -c --argjson run "$run" '.data.node.checkRuns.nodes[]? as $job | $job.annotations.nodes[]?
      | select(.message | test("^outcome="))
      | {run: $run.id, job: $job.databaseId, line: .message}' "$work/suite.json" >>"$work/lines.jsonl"
  fi
done <"$work/candidates.jsonl"

# A failed job with no outcome line among the annotations (an earlier attempt's: only the latest
# attempt's are on the check suite) gives its outcome from its log's last lines.
while IFS= read -r job; do
  [ -n "$job" ] || continue
  jid="$(jq -r '.id' <<<"$job")"
  if [ -z "$(jq -c --argjson j "$jid" 'select(.job == $j)' "$work/lines.jsonl")" ]; then
    if read_log "$work/log.txt" "repos/${REPO}/actions/jobs/${jid}/logs" "${log_flags[@]}"; then
      tail -n 200 "$work/log.txt" | tr -d '\r' | sed -n 's/.*##\[\(notice\|warning\|error\)\]\(outcome=.*\)$/\2/p' | tail -n 1 |
        jq -Rc --argjson j "$job" '{run: $j.run, job: $j.id, line: .}' >>"$work/lines.jsonl"
    fi
  fi
done < <(jq -c 'select(.ran != false and .conclusion != null and (.conclusion | IN("failure", "cancelled", "timed_out")))' "$work/jobs.jsonl")

# 2. The forge state, in one read.
# shellcheck disable=SC2016 # GraphQL variables, not shell ones
STATE_QUERY='query($owner: String!, $name: String!, $health: String!) { repository(owner: $owner, name: $name) {
  issues(states: OPEN, first: 100, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { number
    labels(first: 30) { nodes { name } }
    timelineItems(itemTypes: [LABELED_EVENT], last: 30) { nodes { ... on LabeledEvent { createdAt label { name } } } }
    comments(last: 10) { nodes { createdAt body author { login } } } } }
  pullRequests(first: 50, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { number state merged mergedAt
    baseRefName mergeable author { login } labels(first: 30) { nodes { name } }
    timelineItems(itemTypes: [LABELED_EVENT], last: 30) { nodes { ... on LabeledEvent { createdAt label { name } } } }
    comments(last: 20) { nodes { createdAt body author { login } } } } }
  reports: issues(states: [OPEN, CLOSED], first: 50, labels: [$health], orderBy: {field: UPDATED_AT, direction: DESC}) {
    nodes { number state body } } } }'
if ! read_graphql "$work/state.json" "$STATE_QUERY" -F owner="${REPO%%/*}" -F name="${REPO#*/}" -F health="${HEALTH_LABEL:-loop-health}"; then
  echo '{"data":{"repository":{"issues":{"nodes":[]},"pullRequests":{"nodes":[]},"reports":{"nodes":[]}}}}' >"$work/state.json"
fi

# 3. Red CI on a stage branch, and the live runs.
read_rest "$work/push.json" "repos/${REPO}/actions/runs?event=push&per_page=100" || echo '{"workflow_runs":[]}' >"$work/push.json"
read_rest "$work/queued.json" "repos/${REPO}/actions/runs?status=queued&per_page=100" || echo '{"workflow_runs":[]}' >"$work/queued.json"
read_rest "$work/running.json" "repos/${REPO}/actions/runs?status=in_progress&per_page=100" || echo '{"workflow_runs":[]}' >"$work/running.json"

previous='[]'
if [ -n "$state_file" ] && [ -s "$state_file" ]; then
  previous="$(marker_values loop-health-seen <"$state_file" | jq -Rsc 'split("\n") | map(select(. != "")
    | capture("^(?<id>[0-9a-f]{12}) count=(?<count>[0-9]+) last=(?<last>[^ ]+) issue=(?<issue>[0-9]+|none)$")?)
    | map(.count |= tonumber)')"
fi

mkdir -p "$(dirname "$output")"
jq -s '.' "$work/jobs.jsonl" >"$work/jobs.json"
jq -s '.' "$work/lines.jsonl" >"$work/lines.json"
jq -n \
  --slurpfile runs "$runs_file" \
  --slurpfile jobs "$work/jobs.json" \
  --slurpfile lines "$work/lines.json" \
  --slurpfile state "$work/state.json" \
  --slurpfile push "$work/push.json" \
  --slurpfile queued "$work/queued.json" \
  --slurpfile running "$work/running.json" \
  --argjson previous "$previous" \
  --arg from "$from" --arg to "$to" --argjson now "$now" \
  --argjson complete "$complete" --argjson rest "$rest" --argjson graphql "$graphql" \
  --argjson recurAt "$recur_at" --argjson redHours "$red_hours" \
  --argjson queuedMinutes "$queued_minutes" --argjson personMinutes "$person_minutes" \
  --argjson mergeGrace "$merge_grace_minutes" \
  --arg bot "${BOT_LOGIN:-}" --arg review "${REVIEW_LABEL:-review}" --arg workLabels "${WORK_LABELS:-implement refine triage}" \
  --arg working "${WORKING_LABEL:-}" --arg mergedStage "$merged_stage" \
  --arg stages "${STAGE_BRANCHES:-}" \
  --arg exclude "${EXCLUDE_REPORTS:-}" \
  "${MARKERS_JQ}"'
  def epoch: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
  def minutes_since($t): (($now - ($t | epoch)) / 60 | floor);
  # Expected skips: a run that ended with one of these did what it should by doing nothing.
  def expected_skip: IN("duplicate-in-flight", "no-eligible-change", "soak-pending", "hold", "clear-to-proceed",
    "runners-online", "runner-unverifiable", "not-armed", "already-present", "no-route", "not-a-stage", "no-linked-issue",
    "missing-required-label", "issue-closed", "nothing-to-sweep", "stages-aligned", "ci-recovered", "no-churn",
    "churn-already-reported", "digest-current", "docs-audit-not-due", "nothing-changed", "budget-spent",
    "loop-audit-not-warranted", "loop-audit-cooling", "loop-audit-backpressure", "quiet", "dormant", "advised", "no-verdict",
    "blocked", "acted", "dispatched",
    # nudge-belt runs in every router run, agent runs included, and declines when a belt is recent:
    # routine, which the first live loop-health audit reported as a stall (T040, 12/12/2026).
    "belt-recent");
  def parse_line: capture("^outcome=(?<outcome>[a-z-]+) route=(?<route>[^ ]+) subject=(?<subject>[^ ]+) reason=(?<reason>[a-z-]+)") // null;
  def route_of($name): ($name | (capture("^call-(?<r>[a-z-]+) /")? | .r)) // ($name | split(" / ")[0]);
  def job_of($name): ($name | split(" / ") | last);

  ($jobs[0] | map({key: (.id | tostring), value: .}) | from_entries) as $jobById
  | ($state[0].data.repository) as $repo
  | ($repo.pullRequests.nodes // []) as $prs
  | ($prs | map({key: (.number | tostring), value: .}) | from_entries) as $prByNumber
  | ($workLabels | gsub(","; " ") | split(" ") | map(select(. != ""))) as $workSet
  | ($stages | gsub(","; " ") | split(" ") | map(select(. != ""))) as $stageSet
  | ($mergedStage | split("{stage}")) as $ms
  | def is_merged_stage: (length > (($ms[0] // "") | length) + (($ms[1] // "") | length)) and startswith($ms[0] // "") and endswith($ms[1] // "");
    def label_age($item; $name): ([($item.timelineItems.nodes // [])[] | select(.label.name == $name) | .createdAt] | last) as $t
      | if $t == null then null else minutes_since($t) end;

  # Problems, one event each, before grouping.
  [
    # a) Outcome lines that failed or handed work to a person.
    ($lines[0][] | (.line | parse_line) as $o | select($o != null)
      | select($o.outcome | IN("failed", "handed-to-human"))
      | ($jobById[(.job | tostring)]) as $j
      | {route: (if $o.route != "-" then $o.route elif $j then route_of($j.name) else "-" end),
         job: (if $j then job_of($j.name) else "-" end), step: (if $j and $j.conclusion == "failure" then ($j.step // "-") else "-" end),
         reason: $o.reason, outcome: (if $o.outcome == "failed" then "failed" else "handed-to-person" end),
         at: ($j.completed // $to), url: ($j.runUrl // "")}),
    # b) A failed job whose own outcome line claims a merge the pull request did not get in time (I-106).
    ($lines[0][] | (.line | parse_line) as $o | select($o != null)
      | select($o.reason | IN("merged", "merge-armed"))
      | ($jobById[(.job | tostring)]) as $j | select($j != null and ($j.conclusion | IN("failure", "cancelled")))
      | ($o.subject | ltrimstr("#")) as $n | ($prByNumber[$n]) as $pr
      | select($pr == null or $pr.merged != true or ((($pr.mergedAt | epoch) - ($j.completed | epoch)) / 60 > $mergeGrace))
      | {route: "merge-gate", job: job_of($j.name), step: ($j.step // "-"), reason: "merge-verdict-unmerged", outcome: "failed",
         at: $j.completed, url: $j.runUrl}),
    # c) Failed or cancelled jobs with no outcome line of their own. A job cancelled before it
    #    started (a newer run took its concurrency group) is routine, not a problem.
    ($jobs[0][] | select(.conclusion != null and (.conclusion | IN("failure", "cancelled", "timed_out")))
      | select((.conclusion == "cancelled" and .ran == false) | not)
      | . as $j | select([$lines[0][] | select(.job == $j.id)] | length == 0)
      | {route: route_of(.name), job: job_of(.name), step: (.step // "-"), reason: .conclusion, outcome: "incomplete",
         at: (.completed // $to), url: .runUrl}),
    # d) Agent runs that ended doing nothing for a reason nothing expects.
    ($lines[0][] | (.line | parse_line) as $o | select($o != null and $o.outcome == "no-action")
      | select($o.reason | expected_skip | not)
      | ($jobById[(.job | tostring)]) as $j
      | select(($j.runTitle // "") | startswith("Working ("))
      | {route: (if $o.route != "-" then $o.route else route_of($j.name) end), job: job_of($j.name), step: "-",
         reason: "started-did-nothing", outcome: "stall", at: ($j.completed // $to), url: $j.runUrl}),
    # e) Work waiting for a person past the heartbeat limit.
    ((($repo.issues.nodes // []) + $prs)[] | select((.state // "OPEN") == "OPEN") | . as $i
      | select([.labels.nodes[].name] | index($review)) | label_age($i; $review) as $age
      | select($age != null and $age >= $personMinutes)
      # Each parked item is its own fingerprint, so a new park is new and a lasting one is known.
      | {route: "-", job: "-", step: "#\(.number)", reason: "parked-for-person", outcome: "alarm", at: $to, url: "#\(.number)", minutes: $age}),
    # f) A change waiting between stages for more than a day.
    (($repo.issues.nodes // [])[] | . as $i | [.labels.nodes[].name | select(is_merged_stage)] as $m | select($m | length > 0)
      | ([$m[] | label_age($i; .)] | map(select(. != null)) | min) as $age
      | select($age != null and $age >= 1440)
      | {route: "promote", job: "-", step: "-", reason: "promotion-waiting", outcome: "stall", at: $to, url: "#\(.number)", minutes: $age}),
    # g) Gate retries: two or more gate attempts on one open pull request in the window.
    ($prs[] | select(.state == "OPEN") | . as $p
      | [(.comments.nodes // [])[] | select(.createdAt >= $from) | select(.body | marker_present("agent-merge-gate-attempt"))] | length as $n
      | select($n >= 2)
      | {route: "merge-gate", job: "-", step: "-", reason: "gate-retry", outcome: "stall", at: $to, url: "#\($p.number)", count: $n}),
    # h) Work whose retries ran out.
    (($repo.issues.nodes // [])[] | . as $i
      | select([(.comments.nodes // [])[] | select(.createdAt >= $from) | select(.body | marker_present("agent-retry-exhausted"))] | length > 0)
      | {route: "-", job: "-", step: "-", reason: "retry-exhausted", outcome: "failed", at: $to, url: "#\($i.number)"}),
    # i) CI red on a stage branch past the heartbeat limit.
    ($push[0].workflow_runs // [] | map(select(.head_branch as $b | $stageSet | index($b))) | group_by([.name, .head_branch])[]
      | sort_by(.created_at) | last | select(.status == "completed" and .conclusion == "failure")
      | select(minutes_since(.updated_at) >= $redHours * 60)
      | {route: "-", job: .name, step: .head_branch, reason: "red-stage", outcome: "alarm", at: .updated_at, url: .html_url}),
    # j) Runs queued past the heartbeat limit: no runner takes them.
    ($queued[0].workflow_runs // [] | map(select(minutes_since(.created_at) >= $queuedMinutes)) | select(length > 0)
      | {route: "-", job: "-", step: "-", reason: "queued-no-runner", outcome: "alarm", at: $to, url: (.[0].html_url // ""), count: length}),
    # k) Runnable work while nothing runs: an issue carrying a work label, not reserved, for half an hour.
    ((($running[0].workflow_runs // []) | length) as $busy
      | ($repo.issues.nodes // [])[] | . as $i | [.labels.nodes[].name] as $names
      | select($busy == 0 and ($names | any(. as $l | $workSet | index($l))) and ($names | index($working) | not))
      | ([$names[] | select(. as $l | $workSet | index($l)) | label_age($i; .)] | map(select(. != null)) | max) as $age
      | select($age != null and $age >= 30)
      | {route: "-", job: "-", step: "-", reason: "idle-with-work", outcome: "stall", at: $to, url: "#\(.number)", minutes: $age})
  ] as $events

  # Fingerprints: sha1 is not in jq, so the id is filled in by the shell below from `key`.
  | ($events | group_by([.route, .job, .step, .reason]) | map(
      (.[0] | {route, job, step, reason, outcome}) + {
        key: "\(.[0].route)|\(.[0].job)|\(.[0].step)|\(.[0].reason)",
        count: (map(.count // 1) | add), firstSeen: (map(.at) | min), lastSeen: (map(.at) | max),
        runs: (map(.url) | map(select(. != "")) | unique | .[:3])})) as $groups

  # The reports that already name a fingerprint, open first.
  | ($exclude | split(" ") | map(select(. != "") | tonumber? // empty)) as $excluded
  | ([($repo.reports.nodes // [])[] | select(.number as $n | $excluded | index($n) | not) | . as $r | (.body // "" | marker_values("loop-health-fingerprint")) | {id: ., number: $r.number, state: $r.state}]) as $reported
  | {window: {from: $from, to: $to}, complete: $complete, reads: {rest: $rest, graphql: $graphql},
     groups: $groups, reported: $reported, previous: $previous,
     alarms: {redWork: [$events[] | select(.reason == "red-stage") | .url],
              queuedWork: [$events[] | select(.reason == "queued-no-runner") | .url],
              personWork: [$events[] | select(.reason == "parked-for-person") | .url]}}
' >"$work/facts.json" || {
  echo "::error::loop-health: the facts could not be assembled." >&2
  exit 1
}

# Fingerprint ids: the first 12 hex characters of sha1("route|job|step|reason").
jq -r '.groups[].key' "$work/facts.json" | while IFS= read -r key; do
  printf '%s\t%s\n' "$key" "$(printf '%s' "$key" | sha1sum | cut -c1-12)"
done | jq -Rsc 'split("\n") | map(select(. != "") | split("\t") | {key: .[0], value: .[1]}) | from_entries' >"$work/ids.json"

jq --slurpfile ids "$work/ids.json" --argjson recurAt "$recur_at" '
  . as $f
  | [.groups[] | . as $g | ($ids[0][$g.key]) as $id
      | ([$f.reported[] | select(.id == $id)] | sort_by(if .state == "OPEN" then 0 else 1 end) | .[0]) as $r
      | ([$f.previous[] | select(.id == $id)] | .[0]) as $p
      | (del(.key) | {id: $id} + .) + {seen: (
          if $r != null and $r.state == "OPEN" then "known-open #\($r.number)"
          elif $r != null then "known-closed #\($r.number)"
          elif $p != null then "known-unreported"
          else "new" end)}] as $items
  | ($items | sort_by(-.count, .id)) as $items
  | ([$items[] | select(.seen == "new" and (.outcome | IN("failed", "handed-to-person", "stall")))] | map("new \(.outcome) fingerprint \(.id) (\(.reason))")) as $new
  | ([$items[] | select((.seen | startswith("known-open") | not) and .seen != "new" and .count >= $recurAt)] | map("fingerprint \(.id) recurred \(.count) times")) as $recur
  # An alarm starts the agent when it is new. One the agent has already judged (known-unreported)
  # starts nothing more: while one item waited for a person, every belt past the cooldown started
  # an audit that filed nothing, four a day for as long as it waited (live check T040, 12/12/2026).
  | ([$items[] | select(.outcome == "alarm" and .seen == "new")] | map("alarm \(.reason) (\(.id))")) as $alarm
  | ($new + $recur + $alarm) as $why
  | {window, complete, reads,
     fingerprints: {total: ($items | length), items: $items[:40]},
     alarms,
     trigger: {start: (.complete and ($why | length > 0)), why: (if .complete then ($why | join("; ")) else "the facts are incomplete" end)},
     seenBlock: ([$items[] | "\(.id) count=\(.count) last=\(.lastSeen) issue=\((.seen | (capture("#(?<n>[0-9]+)")? | .n)) // "none")"]
       + [.previous[] | . as $p | select([$items[] | .id] | index($p.id) | not)
          | "\(.id) count=\(.count) last=\(.last) issue=\(.issue)"])}
' "$work/facts.json" >"$work/out.json" || {
  echo "::error::loop-health: the fingerprints could not be assembled." >&2
  exit 1
}

jq 'del(.seenBlock)' "$work/out.json" >"$output"
seen_file="${output%.json}.seen"
jq -r '.seenBlock[]' "$work/out.json" >"$seen_file"

start="$(jq -r '.trigger.start' "$work/out.json")"
why="$(jq -r '.trigger.why' "$work/out.json")"
total="$(jq -r '.fingerprints.total' "$work/out.json")"
[ "$complete" = true ] || echo "::warning::loop-health: incomplete; not read: ${missing[*]}"
echo "loop-health: ${total} fingerprint(s), ${rest} REST and ${graphql} GraphQL reads, complete=${complete}; start=${start}${why:+: ${why}}."
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "complete=${complete}"
    echo "start=${start}"
    echo "why=${why//$'\n'/ }"
    echo "fingerprints=${total}"
    echo "seen-file=${seen_file}"
  } >>"$GITHUB_OUTPUT"
fi
rm -rf "$work"
