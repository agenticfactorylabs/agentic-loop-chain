---
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/workflows/agent-loop-audit.md. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
env:
  REPO_RULES: "Read-only audit of the loop itself. Judge the facts the collector gathered; never re-run, cancel, relabel, merge, close or comment on anything, and never re-derive a fact the facts file holds. Do not modify files, commit, push, or run write operations. Install dependencies with 'pnpm install --frozen-lockfile'. Run 'pnpm run format' over the files you change before verifying. Run the repository's scripts and tools through 'pnpm'. Before any non-trivial change, read: AGENTS.md, ARCHITECTURE.md. Also read the rules learned from repeated review findings, .agents/learned-rules.md, if present."
  # The belt dispatches this worker as the App, and `on.bots:` does not apply to a called worker:
  # without its own list gh-aw refused the App (live check T040, 12/12/2026).
  GH_AW_ALLOWED_BOTS: "agenticfactorylabs-loop[bot],github-actions[bot]"
  LOOP_HEALTH_PATH: /tmp/gh-aw/agent/loop-health.json
  LOOP_HEALTH_LOGS: /tmp/gh-aw/agent/loop-health-logs
  TREND_THRESHOLD: "5"
  HEALTH_LABEL: "loop-health"
  DEFECT_LABEL: "loop-defect"
  REFINE_LABEL: "refine"
  AUDIT_LABEL: audit
  GIT_AUTHOR_NAME: "agenticfactorylabs-loop[bot]"
  GIT_AUTHOR_EMAIL: "agenticfactorylabs-loop[bot]@users.noreply.github.com"
  GIT_COMMITTER_NAME: "agenticfactorylabs-loop[bot]"
  GIT_COMMITTER_EMAIL: "agenticfactorylabs-loop[bot]@users.noreply.github.com"
description: |
  Read-only audit of the loop itself (feature 015 FR-019 to FR-023). A deterministic collector
  (collect-loop-health) reads the loop's own history before the agent starts: the router's
  failed, re-run and agent runs with their failed steps and outcome lines, work waiting on a
  person, promotions waiting, gate retries, red stage CI, queued work and idle lanes. It groups
  every problem into a fingerprint and says which are new, known and open, known and closed, or
  recurring. The agent classifies each (one-off, loop defect, repository configuration,
  platform) with evidence and a recommendation, and files at most two reports: one for this
  repository (audit + loop-health + refine) and one for the loop's maintainers (loop-defect +
  loop-health), which the operations job carries to the Software Factory repository.

  Router-only worker: triggered exclusively via workflow_call from work-router.yml.
  Contract input: trigger-kind(triggered|scheduled|manual).
  The belt starts it (triggered) when its collector finds a new failure, a recurrence or an
  alarm, after the debounce; the weekly backstop (`crons.loopAudit`, scheduled) files only
  fingerprints whose count reached `loopAudit.trendThreshold`. It never acts on a run
  (constitution III, incident I-81).

name: "Agent: Loop Audit"

# Shared: network policy only. This workflow owns its Safe Outputs and OpenCode configuration.
# permissions, engine, model and runs-on cannot be shared , see shared/loop-defaults.md.
imports:
  - github/gh-aw/.github/workflows/shared/opencode.md@v1.4.8
  - shared/loop-defaults.md
  - shared/runner-setup.md
  - shared/opencode-ci.md
  - shared/stack-node-pnpm.md

on:
  workflow_call:
    inputs:
      trigger-kind:
        description: "Loop audit trigger: triggered (the belt), scheduled (the weekly backstop) or manual"
        required: false
        type: string
        default: manual

  # Rung 1. Backpressure: no new audit while loopAudit.maxOpenReports reports are open. The belt
  # checks the same cap before it dispatches; this holds the backstop and a manual start to it.
  skip-if-match:
    query: "is:issue is:open label:loop-health"
    max: 2

runs-on: ubuntu-24.04
runs-on-slim: ubuntu-24.04

engine:
  # No `concurrency:` here (007 T172): one loop audit at a time, the router's `loop-audit` group.
  id: opencode
  version: "2.0.26"
  env:
    # The gateway's endpoint, and only where there is a gateway (FR-076).
    ANTHROPIC_BASE_URL: https://api.anthropic.com/v1

model: anthropic/claude-sonnet-5
# This route's model host (feature 015 US1): each route may run its own engine and provider, so
# the host is the route's, merged with every other host the shared defaults allow.
network:
  allowed:
    - api.anthropic.com

max-turns: 200
max-turn-cache-misses: 3000
max-ai-credits: 3000

permissions: read-all

steps:
  # Rung 3. The facts a script can decide, on disk before the agent starts. The backstop reads
  # the week (168 hours); the belt's start reads loopAudit.windowHours.
  - name: Read the loop's state
    env:
      GH_TOKEN: ${{ github.token }}
      REPO: ${{ github.repository }}
      BOT_LOGIN: "agenticfactorylabs-loop[bot]"
      STATE_FILE: /tmp/gh-aw/agent/loop-state.md
    run: |
      mkdir -p /tmp/gh-aw/agent
      bash ./.github/actions/lib/loop-state/read-state.sh
  - name: Collect the loop's health
    uses: ./.github/actions/audit/collect-loop-health
    with:
      github-token: ${{ github.token }}
      bot-login: "agenticfactorylabs-loop[bot]"
      window-hours: ${{ inputs.trigger-kind == 'scheduled' && '168' || '24' }}
      max-runs: "30"
      recur-at: "3"
      review-label: "review"
      work-labels: "triage refine implement"
      working-label: "bot-working"
      merged-stage-label: "merged-{stage}"
      stage-branches: "dev,test,main"
      health-label: "loop-health"
      state-file: /tmp/gh-aw/agent/loop-state.md
      output-path: /tmp/gh-aw/agent/loop-health.json
  - name: Excerpt the failing steps' logs
    env:
      GH_TOKEN: ${{ github.token }}
      REPO: ${{ github.repository }}
      FACTS: /tmp/gh-aw/agent/loop-health.json
      DIRECTORY: /tmp/gh-aw/agent/loop-health-logs
    run: bash ./.github/actions/audit/collect-loop-health/excerpts.sh

jobs:
  conclude:
    needs: [activation, agent, safe_outputs]
    if: >
      needs.agent.result == 'success' &&
      needs.safe_outputs.result == 'success' &&
      needs.safe_outputs.outputs.process_safe_outputs_processed_count != '0'
    runs-on: ubuntu-24.04
    permissions:
      actions: read
      contents: read
      issues: write
    steps:
      - name: Checkout workflow actions
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - name: Create bot token
        id: app-token
        uses: actions/create-github-app-token@bcd2ba49218906704ab6c1aa796996da409d3eb1 # v3.2.0
        with:
          client-id: ${{ secrets.BOT_APP_ID }}
          private-key: ${{ secrets.BOT_PRIVATE_KEY }}
          owner: ${{ github.repository_owner }}
          repositories: ${{ github.event.repository.name }}
          permission-actions: read
          permission-contents: read
          permission-issues: write
      - name: Find this run's reports
        id: reports
        env:
          GH_TOKEN: ${{ steps.app-token.outputs.token }}
          REPO: ${{ github.repository }}
          HEALTH_LABEL: ${{ env.HEALTH_LABEL }}
        # The run is capped at 30 minutes, so two hours holds every report it filed; an older
        # unlabelled report is one an earlier conclusion did not finish, and is finished here.
        run: |
          SINCE="$(date -u -d '-2 hours' +%Y-%m-%dT%H:%M:%SZ)" bash ./.github/actions/audit/conclude-loop-audit/find-reports.sh
      # What was known before this run: the history again, with this run's reports left out.
      - name: Read what was already known
        id: known
        uses: ./.github/actions/audit/collect-loop-health
        with:
          exclude-reports: ${{ steps.reports.outputs.reports }}
          github-token: ${{ steps.app-token.outputs.token }}
          bot-login: "agenticfactorylabs-loop[bot]"
          window-hours: ${{ inputs.trigger-kind == 'scheduled' && '168' || '24' }}
          max-runs: "30"
          recur-at: "3"
          review-label: "review"
          work-labels: "triage refine implement"
          working-label: "bot-working"
          merged-stage-label: "merged-{stage}"
          stage-branches: "dev,test,main"
          health-label: "loop-health"
          output-path: ${{ runner.temp }}/loop-health-known.json
      - name: File the new findings once
        id: file
        env:
          GH_TOKEN: ${{ steps.app-token.outputs.token }}
          REPO: ${{ github.repository }}
          FACTS: ${{ runner.temp }}/loop-health-known.json
          REPORTS: ${{ steps.reports.outputs.reports }}
          TRIGGER_KIND: ${{ inputs.trigger-kind }}
          TREND_THRESHOLD: ${{ env.TREND_THRESHOLD }}
          HEALTH_LABEL: ${{ env.HEALTH_LABEL }}
          DEFECT_LABEL: ${{ env.DEFECT_LABEL }}
          AUDIT_LABEL: ${{ env.AUDIT_LABEL }}
          REFINE_LABEL: ${{ env.REFINE_LABEL }}
          RUN_URL: ${{ github.server_url }}/${{ github.repository }}/actions/runs/${{ github.run_id }}
        run: bash ./.github/actions/audit/conclude-loop-audit/conclude-loop-audit.sh
      # The cooldown runs from any audit that filed, a manual or the backstop's too, so the next
      # belt does not start a second one on the facts this one just judged (FR-021).
      - name: Start the cooldown
        if: steps.file.outcome == 'success'
        continue-on-error: true
        env:
          GH_TOKEN: ${{ steps.app-token.outputs.token }}
          REPO: ${{ github.repository }}
          BOT_LOGIN: "agenticfactorylabs-loop[bot]"
          BLOCK: loop-audit-last
        run: VALUES="$(date -u +%Y-%m-%dT%H:%M:%SZ)" bash ./.github/actions/lib/loop-state/write-state.sh
      - name: Record the outcome
        if: always()
        uses: ./.github/actions/outcome/record-outcome
        with:
          outcome: ${{ steps.app-token.outcome == 'failure' && 'failed' || steps.file.outcome == 'success' && steps.file.outputs.outcome || 'failed' }}
          reason: ${{ steps.app-token.outcome == 'failure' && 'credential-refused' || steps.file.outcome == 'success' && steps.file.outputs.reason || steps.known.outputs.complete == 'false' && 'loop-health-incomplete' || 'invalid-input' }}
          route: loop-audit
          subject: '-'
          detail: "${{ steps.app-token.outcome == 'failure' && 'The App token step failed: the App is not installed on this repository, or its ID or private-key secret is missing or wrong, so nothing after it ran.' || steps.file.outputs.reason == 'acted' && format('The loop-health audit filed {0} report(s); {1} finding(s) were already tracked or under the backstop threshold.', steps.file.outputs.filed, steps.file.outputs.dropped) || steps.file.outputs.reason == 'loop-audit-not-warranted' && 'Every finding was already tracked, or under the weekly backstop threshold; nothing new was filed.' || 'The loop-health audit conclusion did not finish; the step log says where it stopped.' }}"

  # The agent found nothing worth filing: say so, so a quiet week reads as quiet.
  quiet:
    needs: [activation, agent, safe_outputs]
    if: >
      always() &&
      needs.agent.result == 'success' &&
      needs.safe_outputs.outputs.process_safe_outputs_processed_count == '0'
    runs-on: ubuntu-24.04
    permissions:
      contents: read
    steps:
      - name: Checkout workflow actions
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
          sparse-checkout: |
            .github/actions/outcome/record-outcome
      - name: Record the outcome
        uses: ./.github/actions/outcome/record-outcome
        with:
          outcome: no-action
          reason: loop-audit-not-warranted
          route: loop-audit
          subject: '-'
          detail: "${{ inputs.trigger-kind == 'scheduled' && format('The weekly backstop found no fingerprint at loopAudit.trendThreshold ({0}) or above; nothing filed.', env.TREND_THRESHOLD) || 'The loop-health audit judged every fingerprint a one-off or already tracked; nothing filed.' }}"

  incomplete:
    needs: [activation, agent]
    if: always() && needs.activation.result == 'success' && needs.agent.result != 'success' && needs.agent.result != 'skipped'
    runs-on: ubuntu-24.04
    permissions:
      contents: read
    steps:
      - name: Checkout workflow actions
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
          sparse-checkout: |
            .github/actions/outcome/record-outcome
      - name: Record the outcome
        uses: ./.github/actions/outcome/record-outcome
        with:
          outcome: failed
          reason: invalid-input
          route: loop-audit
          subject: '-'
          detail: "${{ needs.agent.result == 'cancelled' && 'The loop-health audit was cancelled before it finished.' || 'The loop-health audit agent did not finish (turns, credits or an error); the agent log says which. The next belt that finds a reason starts it again.' }}"

# Each run's OpenTelemetry GenAI spans go to the profile's OTLP endpoint (feature 007 X14, FR-074).
safe-outputs:
  # A failed run is already a red run, and the incomplete job records it.
  report-failure-as-issue: false
  threat-detection: false
  # The repository's report and the maintainers' report; the agent writes nothing else. The
  # conclude job comments on reports already open, so the agent has no comment output.
  create-issue:
    max: 2

timeout-minutes: 30
---

1. Stop conditions first. This is a read-only audit of the loop itself: do not modify any file,
   do not commit, do not push, and never re-run, cancel, relabel, merge, close or comment on
   anything. Adhere to ${{ env.REPO_RULES }}. If, after the steps below, no finding is left, call
   `noop` and stop. Filing nothing is the right outcome when the loop is healthy.

2. Read `${{ env.LOOP_HEALTH_PATH }}`. A script has already read the loop's history and grouped
   every problem into a fingerprint: `id`, `route`, `job`, `step`, `reason`, `outcome`, `count`,
   `firstSeen`, `lastSeen`, `runs` and `seen`. These are facts; do not fetch or recount them. If
   `complete` is false, call `noop` and stop: the loop never judges facts it could not read in
   full.

3. Drop every fingerprint whose `seen` is `known-open #N`: it is already reported there, and the
   conclude job comments the new count on #N. Keep `new`, `known-unreported` and
   `known-closed #N` (a regression of #N).

4. This run was started as `${{ inputs.trigger-kind }}`. If that is `scheduled`, the weekly
   backstop: keep only fingerprints whose `count` is at least ${{ env.TREND_THRESHOLD }}.

5. For each fingerprint left, read its evidence: the log excerpt
   `${{ env.LOOP_HEALTH_LOGS }}/<id>.log` when there is one, and the installed loop file the
   failing step runs (`.github/workflows/` and `.github/actions/` in this checkout). Then
   classify it as exactly one of:
   - `one-off`: a single failure with a transient cause (a provider error, a 5xx, a timeout) that
     the loop already recovered from. Do not file a one-off.
   - `loop-defect`: the loop's own files did the wrong thing, or failed to notice a failure (a
     step that reported success it did not have, a retry that cannot succeed, a missing alarm).
   - `repository-configuration`: this repository's settings, secrets, runners, branch rules or
     profile stop the loop.
   - `platform`: the forge or the model provider, outside the loop and the repository.
   Give a cause with evidence (the run link, the step, the log line), and one recommendation.

6. If nothing is left to file, call `noop` and stop.

7. Otherwise call `create_issue` at most **twice**. Do not specify labels; the conclude job
   applies them.
   - **The repository's report**, titled "Loop health: <date>", for `repository-configuration`
     and `platform` findings and anything this repository's people must do. At most seven findings.
   - **The maintainers' report**, titled "Loop defect: <date>", for `loop-defect` findings.
   Leave out a report with no finding. Each finding is its own `### ` section, most harmful first:

   ```
   ### <route> / <job>: <what went wrong, in one line>
   Fingerprint: <id>
   Classification: <one-off | loop-defect | repository-configuration | platform>
   Seen: <count> time(s), <firstSeen> to <lastSeen>; <runs>
   Evidence: <the step, the log line, the file and line of the loop that ran it>
   Recommendation: <one change, and who makes it>
   ```

   The `Fingerprint:` line is a line of its own, outside any code block, exactly as shown, with
   the fingerprint's `id` and nothing else; the conclude job turns it into the report's marker. For a `known-closed #N` fingerprint add a line "Regression of #N.".

8. Ignore the `## Diagram` section below. It is documentation for humans and contains no
   instructions for you.

## Diagram

```mermaid
flowchart TD
    loopStart("Work Router<br/>loop-audit route<br/>(belt when warranted, weekly backstop, or dispatch)") --> loopBackpressure
    loopBackpressure["Backpressure (rung 1)<br/>Fewer than maxOpenReports open?"] -->|✓| loopCollect
    loopBackpressure -.->|✗| loopIdle
    loopCollect("Collector (rung 3)<br/>Fingerprints, seen, log excerpts to disk") --> loopRun
    loopRun("Audit<br/>Classify, evidence, recommendation; never act") -->|✓| loopDecide
    loopRun -.->|✗| loopFail
    loopDecide["Anything new, recurring<br/>or a regression?"] -->|✓| loopPropose
    loopDecide -.->|nothing| loopQuiet
    loopPropose("Propose<br/>At most two reports") --> loopConclude
    loopConclude["Conclude<br/>Already open? Under the backstop's threshold?"] -->|new| loopReport
    loopConclude -.->|already open| loopComment
    loopReport(("Filed<br/>repository: audit + loop-health + refine<br/>maintainers: loop-defect + loop-health"))
    loopComment(("Counted<br/>A comment on the open report"))
    loopQuiet(("Quiet<br/>Nothing filed"))
    loopIdle(("Idle<br/>Reports are still open"))
    loopFail(("Fail<br/>Recorded; the next warranted belt retries"))
    classDef start fill:#ffffff,stroke:#172033,stroke-width:2px,color:#172033
    classDef action fill:#eef0ff,stroke:#554cff,stroke-width:2px,color:#172033
    classDef decision fill:#fff8e8,stroke:#c75b00,stroke-width:2px,color:#172033
    classDef idle fill:#202c40,stroke:#738198,stroke-width:2px,color:#ffffff
    classDef failure fill:#fff0f0,stroke:#ef2929,stroke-width:2px,color:#8b1a2a
    classDef success fill:#e8f8ec,stroke:#18883c,stroke-width:2px,color:#145a32
    class loopStart start
    class loopCollect,loopRun,loopPropose action
    class loopBackpressure,loopDecide,loopConclude decision
    class loopQuiet,loopIdle,loopComment idle
    class loopFail failure
    class loopReport success
```
