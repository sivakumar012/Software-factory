---
name: factory
description: >
  Orchestrate the issue-to-PR multi-agent software factory.
  Turns GitHub Issues labelled `factory` into tested, reviewed Pull Requests
  through a deterministic pipeline:
  Issue → Intake → Spec → Build → Gate → Parallel Review → Approve → PR.
triggers:
  - /factory
---

# Software Factory — Skill

## Overview

The Software Factory is an **issue-driven, multi-agent build pipeline** that
lives entirely in this repository. Every state transition is owned by the
deterministic CLI at `factory/bin/job`. Agents read their role prompts from
`.agent/skills/factory/agents/`. The factory never modifies files outside a
job's isolated Git worktree.

```
GitHub Issue (label: factory)
        │
        ▼
  [Intake Agent]  ── REJECT ──▶ gh issue comment + job rejected
        │ ACCEPT
        ▼
  [Spec Writer]
        │
        ▼
  [Builder Agent] ── BLOCKED ──▶ decision.md + job needs-human
        │ READY
        ▼
  [checks.sh Gate]  ── FAIL ──▶ rework loop
        │ PASS
        ▼
  ┌─────┴──────────────────────────────────┐
  │  Parallel Reviewers (sub-agents)       │
  │   reviewer-code  (always)              │
  │   reviewer-security  (MEDIUM + HIGH)   │
  │   reviewer-ux    (if UI changes)       │
  │   reviewer-ui    (if UI changes)       │
  └─────┬──────────────────────────────────┘
        │ all PASS
        ▼
  [Approver Agent]
        │
   ┌────┴────┐
   │         │
APPROVE   ESCALATE
(LOW)   (MEDIUM/HIGH)
   │         │
auto-merge  open PR
   │         │
  done   needs-human
```

---

## Commands

### `/factory run`

Process up to `concurrency` (default: 3) queued issues in parallel.

**Control loop:**

```bash
FACTORY_ROOT="$(git rev-parse --show-toplevel)/factory"
CONFIG="$FACTORY_ROOT/config.json"
CONCURRENCY="$(jq -r '.concurrency' "$CONFIG")"
LABEL="$(jq -r '.label' "$CONFIG")"

# 1. Poll for open issues with the factory label
ISSUES="$(factory/bin/job queue | jq -r '.[].number')"

# 2. Dispatch up to CONCURRENCY issues as parallel sub-agents
COUNT=0
for ISSUE in $ISSUES; do
  [[ $COUNT -ge $CONCURRENCY ]] && break

  # Skip issues that already have an active job
  EXISTING="$(find "$FACTORY_ROOT/jobs" -name "job.json" \
    -exec jq -r "select(.issue_number == $ISSUE) | .id" {} \; 2>/dev/null | head -1)"
  [[ -n "$EXISTING" ]] && continue

  # Create the job (branch + worktree + job.json)
  factory/bin/job create "$ISSUE"
  JOB_ID="$(ls "$FACTORY_ROOT/jobs" | grep "factory-${ISSUE}-" | tail -1)"

  # Dispatch the intake sub-agent
  factory/bin/run-agent --mode antigravity intake "$JOB_ID"
  (( COUNT++ )) || true
done
```

Each dispatched sub-agent runs its role prompt autonomously and calls
`factory/bin/job advance` when done, which triggers the next stage.

---

### `/factory run <issue-number>`

Process a single specific issue, bypassing the queue poll.

```bash
ISSUE="<issue-number>"
FACTORY_ROOT="$(git rev-parse --show-toplevel)/factory"

# Create job (idempotent — returns existing job if already created)
factory/bin/job create "$ISSUE"
JOB_ID="$(ls "$FACTORY_ROOT/jobs" | grep "factory-${ISSUE}-" | tail -1)"

echo "Job created: $JOB_ID"
echo "Dispatching intake agent..."
factory/bin/run-agent --mode antigravity intake "$JOB_ID"
```

After intake completes and advances to `spec`, dispatch the spec writer:
```bash
factory/bin/run-agent --mode antigravity spec "$JOB_ID"
```

Continue stage by stage (or let the control loop advance automatically).

---

### `/factory approve <job-id>`

Manually trigger the approver agent on a job that is in `needs-human` or
`approve` state (e.g. after a human resolves an escalation).

```bash
JOB_ID="<job-id>"
FACTORY_ROOT="$(git rev-parse --show-toplevel)/factory"
JOB_JSON="$FACTORY_ROOT/jobs/$JOB_ID/job.json"

STATUS="$(jq -r '.status' "$JOB_JSON")"
echo "Job $JOB_ID current status: $STATUS"

# Re-advance to approve stage so the approver has a clean entry
factory/bin/job advance "$JOB_ID" approve

# Dispatch approver sub-agent
factory/bin/run-agent --mode antigravity approver "$JOB_ID"
```

---

### `/factory status [job-id]`

Print status of all jobs, or a single job:

```bash
# All jobs
factory/bin/job list | jq '[.[] | {id, status, risk, rework_rounds, updated_at}]'

# Single job
factory/bin/job status <job-id>
```

---

### `/factory cleanup <job-id>`

Remove the Git worktree and temporary branch after a job reaches a terminal
state (`done` or `rejected`):

```bash
factory/bin/job cleanup <job-id>
```

This is safe to run only on terminal-state jobs. The job directory
(`factory/jobs/<job-id>/`) is **kept** for audit purposes; only the worktree
and branch are removed.

---

### `/factory rework <job-id> "<notes>"`

Record human feedback and reset the job to the `build` stage for another
implementation round.

```bash
JOB_ID="<job-id>"
NOTES="<notes>"
FACTORY_ROOT="$(git rev-parse --show-toplevel)/factory"
JOB_JSON="$FACTORY_ROOT/jobs/$JOB_ID/job.json"

# Check rework rounds remaining
ROUNDS="$(jq -r '.rework_rounds' "$JOB_JSON")"
MAX="$(jq -r '.max_rework_rounds' "$JOB_JSON")"
echo "Rework round $((ROUNDS + 1)) of $MAX"

# Record feedback (auto-escalates to needs-human if max rounds exceeded)
factory/bin/job feedback "$JOB_ID" "$NOTES"

# If still in build state, re-dispatch the builder
NEW_STATUS="$(jq -r '.status' "$JOB_JSON")"
if [[ "$NEW_STATUS" == "build" ]]; then
  factory/bin/run-agent --mode antigravity builder "$JOB_ID"
fi
```

---

## Full Pipeline Stage-by-Stage Control Loop

When an orchestrating agent (you) runs the pipeline end-to-end, follow this
exact sequence. Each `factory/bin/run-agent` call dispatches a sub-agent;
wait for it to complete (artifact written + `job.json` status advanced) before
proceeding to the next stage.

```
Stage 1 — INTAKE
  Dispatch: factory/bin/run-agent --mode antigravity intake <job-id>
  Wait for: factory/jobs/<job-id>/intake.md  AND  job status == "spec" or "rejected"
  On REJECT/CLARIFY: pipeline ends.

Stage 2 — SPEC
  Dispatch: factory/bin/run-agent --mode antigravity spec <job-id>
  Wait for: factory/jobs/<job-id>/spec.md  AND  job status == "build"

Stage 3 — BUILD
  Dispatch: factory/bin/run-agent --mode antigravity builder <job-id>
  Wait for: factory/jobs/<job-id>/build.md  AND  job status == "gate" or "needs-human"
  On BLOCKED (needs-human): pipeline pauses for human intervention.

Stage 4 — GATE  (checks.sh — run inline or as sub-agent)
  Run:    WORKTREE="$(jq -r '.worktree' job.json)" bash factory/checks.sh
  On FAIL: trigger rework (factory/bin/job feedback <job-id> "Gate failed: <output>")
  On PASS: factory/bin/job advance <job-id> review

Stage 5 — PARALLEL REVIEW  (dynamic routing — see below)
  Dispatch reviewers as CONCURRENT sub-agents.
  Wait for ALL to complete before advancing.

Stage 6 — APPROVE
  Dispatch: factory/bin/run-agent --mode antigravity approver <job-id>
  Wait for: factory/jobs/<job-id>/decision.md  AND  job status == "done" or "needs-human"
```

---

## Dynamic Routing Rules

Apply these rules **every time** reviewers are dispatched (Stages 5).

### Rule 1 — Security Reviewer Routing

```bash
RISK="$(jq -r '.risk' "$JOB_JSON")"

if [[ "$RISK" == "LOW" ]]; then
  # Skip security reviewer entirely for LOW risk
  REVIEWERS=(reviewer-code)
  echo "LOW risk: skipping reviewer-security"
else
  # MEDIUM and HIGH always get security review
  REVIEWERS=(reviewer-code reviewer-security)
fi
```

### Rule 2 — UI/UX Reviewer Routing

```bash
# Check if the builder diff touches any UI files
HAS_UI_CHANGES="$(git -C "$WORKTREE" diff main...HEAD --name-only \
  | grep -cE '\.(tsx?|jsx?|css|scss|html|svelte|vue)$' || echo 0)"

if [[ "$HAS_UI_CHANGES" -gt 0 ]]; then
  REVIEWERS+=("reviewer-ux" "reviewer-ui")
  echo "UI changes detected: adding reviewer-ux and reviewer-ui"
else
  echo "No UI changes: skipping reviewer-ux and reviewer-ui"
fi
```

### Rule 3 — Code Reviewer Model Escalation (HIGH risk)

```bash
if [[ "$RISK" == "HIGH" ]]; then
  # run-agent handles this automatically via job.json risk field
  # Confirm: reviewer-code will use "reasoning" tier (gemini-2.5-pro-thinking)
  echo "HIGH risk: reviewer-code escalated to reasoning model tier"
fi
```

### Rule 4 — Rework Round Enforcement

```bash
ROUNDS="$(jq -r '.rework_rounds' "$JOB_JSON")"
MAX="$(jq -r '.max_rework_rounds' "$JOB_JSON")"

if [[ "$ROUNDS" -ge "$MAX" ]]; then
  echo "Max rework rounds ($MAX) reached — escalating to needs-human"
  factory/bin/job advance "$JOB_ID" needs-human
  # Do NOT dispatch builder again; alert human via GitHub comment
  gh issue comment "$ISSUE_NUMBER" \
    --body "⚠️ Software Factory: max rework rounds ($MAX) reached for job \`$JOB_ID\`. Human intervention required."
  exit 0
fi
```

---

## Dispatching Parallel Reviewers

```bash
# Build the reviewer list using the routing rules above
# Then dispatch each as a concurrent sub-agent:

for ROLE in "${REVIEWERS[@]}"; do
  factory/bin/run-agent --mode antigravity "$ROLE" "$JOB_ID" &
done

# Wait for all reviewer artifacts to appear
for ROLE in "${REVIEWERS[@]}"; do
  ARTIFACT_MAP=(
    "reviewer-code:review-code.md"
    "reviewer-security:review-security.md"
    "reviewer-ux:review-ux.md"
    "reviewer-ui:review-ui.md"
  )
  for mapping in "${ARTIFACT_MAP[@]}"; do
    [[ "${mapping%%:*}" == "$ROLE" ]] && ARTIFACT="${mapping##*:}" && break
  done
  while [[ ! -f "$JOB_DIR/$ARTIFACT" ]]; do sleep 5; done
  echo "Reviewer $ROLE complete: $(head -1 "$JOB_DIR/$ARTIFACT")"
done

# Check all verdicts
ALL_PASS=1
for ROLE in "${REVIEWERS[@]}"; do
  # (map role to artifact as above)
  VERDICT="$(head -1 "$JOB_DIR/$ARTIFACT")"
  if [[ "$VERDICT" != "VERDICT: PASS" ]]; then
    ALL_PASS=0
    echo "CHANGES requested by $ROLE"
  fi
done

if [[ "$ALL_PASS" == "1" ]]; then
  factory/bin/job advance "$JOB_ID" approve
else
  # Collect all CHANGES feedback and trigger rework
  FEEDBACK="Reviewer(s) requested changes:"$'\n'
  for ROLE in "${REVIEWERS[@]}"; do
    # (map role to artifact as above)
    VERDICT="$(head -1 "$JOB_DIR/$ARTIFACT")"
    [[ "$VERDICT" == "VERDICT: CHANGES" ]] && \
      FEEDBACK+="[$ROLE] $(grep -A3 'Blocking' "$JOB_DIR/$ARTIFACT" | head -5)"$'\n'
  done
  factory/bin/job feedback "$JOB_ID" "$FEEDBACK"
fi
```

---

## Headless / Batch Mode

For unattended overnight runs, use `--mode headless`:

```bash
# Run the full pipeline headlessly for a specific issue
ISSUE=42
factory/bin/job create "$ISSUE"
JOB_ID="$(ls factory/jobs | grep "factory-${ISSUE}-" | tail -1)"

for STAGE in intake spec builder; do
  factory/bin/run-agent --mode headless --cli gemini "$STAGE" "$JOB_ID"
done

WORKTREE="$(jq -r '.worktree' "factory/jobs/$JOB_ID/job.json")"
WORKTREE="$WORKTREE" bash factory/checks.sh
factory/bin/job advance "$JOB_ID" review

# Apply routing rules, then run reviewers headlessly
for ROLE in "${REVIEWERS[@]}"; do
  factory/bin/run-agent --mode headless --cli gemini "$ROLE" "$JOB_ID"
done

factory/bin/run-agent --mode headless --cli gemini approver "$JOB_ID"
```

---

## Invariants — NEVER Violate These

1. **Single writer:** Only `factory/bin/job` writes `factory/jobs/<id>/job.json`.
   No agent, no script, no human should write that file directly.

2. **Worktree isolation:** Every job gets its own Git worktree and port.
   Agents MUST only modify files inside `$WORKTREE`.
   Never modify files in the main worktree during a factory job.

3. **Stage machine:** Always use `factory/bin/job advance` for transitions.
   Never set `.status` directly in the JSON.

4. **Port isolation:** Use only the port assigned in `job.json`. Never
   start a dev server on a port not assigned to this job.

5. **No force-merges:** The approver is the only agent that merges PRs.
   Never call `gh pr merge` outside the approver agent.

---

## Job Status Reference

| Status | Meaning |
|--------|---------|
| `intake` | Intake agent evaluating the issue |
| `spec` | Spec writer producing acceptance criteria |
| `build` | Builder implementing the change |
| `gate` | CI gate (`checks.sh`) running |
| `review` | Parallel reviewers running |
| `approve` | Approver making final decision |
| `done` | PR merged successfully |
| `needs-human` | Escalated — human action required |
| `rejected` | Issue rejected at intake |

---

## File Layout Reference

```
.agent/skills/factory/
├── SKILL.md                    ← this file (skill definition + control loop)
└── agents/
    ├── intake.md               ← intake role prompt
    ├── spec-writer.md          ← spec writer role prompt
    ├── builder.md              ← builder role prompt
    ├── reviewer-code.md        ← code review role prompt
    ├── reviewer-security.md    ← security review role prompt
    ├── reviewer-ux.md          ← UX review role prompt (browser agent)
    ├── reviewer-ui.md          ← UI review role prompt (browser agent)
    └── approver.md             ← approver role prompt

factory/
├── config.json                 ← concurrency, ports, model tiers
├── checks.sh                   ← deterministic CI gate
├── bin/
│   ├── job                     ← sole writer of job.json
│   └── run-agent               ← sub-agent dispatcher
└── jobs/
    └── <job-id>/               ← (git-ignored)
        ├── job.json            ← canonical job state
        ├── intake.md           ← intake artifact
        ├── spec.md             ← spec artifact
        ├── build.md            ← build artifact
        ├── review-code.md      ← code review artifact
        ├── review-security.md  ← security review artifact
        ├── review-ux.md        ← UX review artifact
        ├── review-ui.md        ← UI review artifact
        ├── decision.md         ← approver artifact
        ├── dispatch-*.json     ← sub-agent dispatch records
        └── feedback-N.md       ← human feedback rounds
```
