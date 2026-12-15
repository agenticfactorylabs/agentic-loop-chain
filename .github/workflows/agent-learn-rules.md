---
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/workflows/agent-learn-rules.md. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
env:
  REPO_RULES: "Read-only. Word one rule for each group of repeated merge-gate findings the collector wrote, from the assessments that raised them. Never choose, add or drop a group; do not modify files, commit, push, or run write operations. Install dependencies with 'pnpm install --frozen-lockfile'. Run 'pnpm run format' over the files you change before verifying. Run the repository's scripts and tools through 'pnpm'. Before any non-trivial change, read: AGENTS.md, ARCHITECTURE.md. Also read the rules learned from repeated review findings, .agents/learned-rules.md, if present."
  # The router dispatches this worker as the App, and `on.bots:` does not apply to a called
  # worker (feature 015 T040).
  GH_AW_ALLOWED_BOTS: "agenticfactorylabs-loop[bot],github-actions[bot]"
  FINDING_GROUPS: /tmp/gh-aw/agent/finding-groups.json
  ASSESSMENTS: /tmp/gh-aw/agent/assessments
  LEARNED_RULES_PATH: ".agents/learned-rules.md"
  PROPOSAL_LABEL: "learned-rule-proposal"
description: |
  The repeated-findings pass (feature 016 FR-022 to FR-026). A deterministic collector
  (learn/collect-findings) reads the merge gate's `gate-finding` markers in the last
  learnedRules.windowDays days, groups them by check and area, and keeps each group seen on at
  least learnedRules.minOccurrences pull requests that has no proposal open or just decided; at
  most three. The agent words one rule per group from the assessments that raised it. The
  conclude job checks the rules and proposes each by pull request to the learned-rules document,
  which a person must merge: the pull request has no issue marker, and the document is a
  protected file.

  Router-only worker: triggered exclusively via workflow_call from work-router.yml.
  Contract input: trigger-kind(scheduled|manual).
  Installed only when learnedRules.enabled.

name: "Agent: Learn Rules"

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
        description: "Learn-rules trigger: scheduled (the weekly clock) or manual"
        required: false
        type: string
        default: manual

runs-on: ubuntu-24.04
runs-on-slim: ubuntu-24.04

engine:
  # No `concurrency:` here (007 T172): one pass at a time, the router's `learn-rules` group.
  id: opencode
  version: "2.0.26"
  env:
    ANTHROPIC_BASE_URL: https://api.anthropic.com/v1

model: anthropic/claude-sonnet-5
network:
  allowed:
    - api.anthropic.com

max-turns: 100
max-turn-cache-misses: 3000
max-ai-credits: 2000

permissions: read-all

steps:
  # Rung 3. Which groups are due, and what the gate wrote about them, on disk before the agent
  # starts. The agent words rules; it never picks the groups.
  - name: Collect the repeated findings
    id: collect
    uses: ./.github/actions/learn/collect-findings
    with:
      github-token: ${{ github.token }}
      bot-login: "agenticfactorylabs-loop[bot]"
      window-days: "30"
      min-occurrences: "3"
      proposal-label: "learned-rule-proposal"
      output-path: /tmp/gh-aw/agent/finding-groups.json
  - name: Put the cited assessments on disk
    env:
      GH_TOKEN: ${{ github.token }}
      REPO: ${{ github.repository }}
      BOT_LOGIN: "agenticfactorylabs-loop[bot]"
      GROUPS: /tmp/gh-aw/agent/finding-groups.json
      DIRECTORY: /tmp/gh-aw/agent/assessments
    run: bash ./.github/actions/learn/collect-findings/assessments.sh

jobs:
  conclude:
    needs: [activation, agent, safe_outputs]
    if: always() && needs.activation.result == 'success' && needs.agent.result == 'success'
    runs-on: ubuntu-24.04
    permissions:
      contents: read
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
          permission-contents: write
          permission-issues: write
          permission-pull-requests: write
      - name: Download agent output
        id: output
        uses: ./.github/actions/safe-outputs/download-agent-output
        with:
          artifact-name: ${{ needs.activation.outputs.artifact_prefix }}agent
      # The groups again, read in this job: the agent's copy is not trusted to say which are due.
      - name: Collect the repeated findings again
        id: collect
        uses: ./.github/actions/learn/collect-findings
        with:
          github-token: ${{ steps.app-token.outputs.token }}
          bot-login: "agenticfactorylabs-loop[bot]"
          window-days: "30"
          min-occurrences: "3"
          proposal-label: "learned-rule-proposal"
          output-path: ${{ runner.temp }}/finding-groups.json
      - name: Propose each rule by pull request
        id: propose
        if: steps.collect.outputs.complete == 'true'
        uses: ./.github/actions/learn/conclude-learn-rules
        with:
          token: ${{ steps.app-token.outputs.token }}
          groups-file: ${{ runner.temp }}/finding-groups.json
          output-file: ${{ steps.output.outputs.output-file }}
          learned-rules-path: ${{ env.LEARNED_RULES_PATH }}
          proposal-label: ${{ env.PROPOSAL_LABEL }}
      - name: Record the outcome
        if: always()
        uses: ./.github/actions/outcome/record-outcome
        with:
          outcome: ${{ steps.app-token.outcome == 'failure' && 'failed' || steps.propose.outcome == 'success' && steps.propose.outputs.outcome || 'failed' }}
          reason: ${{ steps.app-token.outcome == 'failure' && 'credential-refused' || steps.propose.outcome == 'success' && steps.propose.outputs.reason || 'invalid-input' }}
          route: learn-rules
          subject: '-'
          detail: "${{ steps.app-token.outcome == 'failure' && 'The App token step failed: the App is not installed on this repository, or its ID or private-key secret is missing or wrong, so nothing after it ran.' || steps.propose.outcome == 'success' && steps.propose.outputs.detail || steps.collect.outputs.complete != 'true' && 'The gate''s findings could not be read in full, so nothing was proposed; the next run tries again.' || 'The repeated-findings conclusion did not finish; the step log says where it stopped.' }}"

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
          route: learn-rules
          subject: '-'
          detail: "${{ needs.agent.result == 'cancelled' && 'The repeated-findings pass was cancelled before it finished.' || 'The repeated-findings agent did not finish (turns, credits or an error); the agent log says which. The next scheduled run tries again.' }}"

# Each run's OpenTelemetry GenAI spans go to the profile's OTLP endpoint (feature 007 X14, FR-074).
safe-outputs:
  # Staged: the agent's items are read by the conclude job, which checks them against the
  # collector's groups and opens the pull requests with the App token; gh-aw writes nothing.
  staged: true
  report-failure-as-issue: false
  threat-detection: false
  # One item per group, the group as its title and the rule as its body; never an issue.
  create-issue:
    max: 3

timeout-minutes: 20
---

1. Stop conditions first. This is read-only: do not modify any file, do not commit, do not push,
   and do not comment on anything. Adhere to ${{ env.REPO_RULES }}.

2. Read `${{ env.FINDING_GROUPS }}`. A script has already chosen the groups: each is one kind of
   merge-gate finding (`check`, `name`) about one area of the code (`area`), seen on `count`
   pull requests (`prs`). The assessments that raised it are in
   `${{ env.ASSESSMENTS }}/<n>.md`, one file per number in `assessments`. These are facts; do not
   fetch, recount, add or drop a group. If the file holds no group, call `noop` and stop.

3. For each group, read its assessments and find what the findings have in common: the risk the
   gate kept flagging in that area, and what a change there should do so the gate need not flag
   it. Read the area's code in this checkout if it helps you be specific.

4. For each group call `create_issue` exactly once. It is not filed: the conclude job reads it.
   - The title is the group's `group` value exactly, such as `8/src/billing`, and nothing else.
   - The body is the rule: one short imperative sentence a developer can follow in that area,
     then a line starting `Why:` with one sentence on the risk the findings kept naming. At most
     600 characters, plain text, no `>` character, no headings, no links. Name the area, not
     a pull request.

   Do not specify labels. Do not call `create_issue` for anything that is not a group.

5. Ignore the `## Diagram` section below. It is documentation for humans and contains no
   instructions for you.

## Diagram

```mermaid
flowchart TD
    learnStart("Work Router<br/>learn-rules route<br/>(weekly clock or dispatch)") --> learnCollect
    learnCollect("Collector (rung 3)<br/>gate-finding markers grouped by check and area") --> learnDue
    learnDue{"A group on minOccurrences<br/>pull requests, no proposal?"} -->|✓| learnWord
    learnDue -.->|none| learnQuiet
    learnWord("Agent<br/>One rule per group, from the assessments") --> learnCheck
    learnCheck{"Conclude<br/>One valid rule per group?"} -->|✓| learnPropose
    learnCheck -.->|✗| learnFail
    learnPropose(("Proposed<br/>A pull request a person must merge"))
    learnQuiet(("Quiet<br/>Nothing due"))
    learnFail(("Refused<br/>Recorded; nothing proposed"))
    classDef start fill:#ffffff,stroke:#172033,stroke-width:2px,color:#172033
    classDef action fill:#eef0ff,stroke:#554cff,stroke-width:2px,color:#172033
    classDef decision fill:#fff8e8,stroke:#c75b00,stroke-width:2px,color:#172033
    classDef idle fill:#202c40,stroke:#738198,stroke-width:2px,color:#ffffff
    classDef failure fill:#fff0f0,stroke:#ef2929,stroke-width:2px,color:#8b1a2a
    classDef success fill:#e8f8ec,stroke:#18883c,stroke-width:2px,color:#145a32
    class learnStart start
    class learnCollect,learnWord action
    class learnDue,learnCheck decision
    class learnQuiet idle
    class learnFail failure
    class learnPropose success
```
