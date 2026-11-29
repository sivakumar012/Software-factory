# Software Factory — Repository Instructions

> **This file is loaded by every Antigravity session in this repository.**
> It defines the rules, commands, and invariants every agent must follow.

---

## What is the Software Factory?

This repository runs an **issue-driven, multi-agent build pipeline** that turns
GitHub Issues labelled `factory` into tested, reviewed Pull Requests
automatically. The pipeline is fully defined in `.agent/skills/factory/`.

**You are an agent working inside this repository. These rules are mandatory.**

---

## `/factory` Commands

Recognise and respond to the following slash commands in any session:

| Command | Action |
|---------|--------|
| `/factory run` | Poll the GitHub issue queue and process up to `concurrency` issues in parallel using Antigravity sub-agents |
| `/factory run <issue-number>` | Process a single specific GitHub issue through the full pipeline |
| `/factory approve <job-id>` | Manually trigger the approver agent on an escalated job |
| `/factory rework <job-id> "<notes>"` | Record human feedback and restart the build stage |
| `/factory status` | List all active jobs and their current stage |
| `/factory status <job-id>` | Show full `job.json` for a specific job |
| `/factory cleanup <job-id>` | Remove worktree and branch after merge/rejection |

**When you receive any `/factory` command:**

1. Read `.agent/skills/factory/SKILL.md` before taking any action.
2. Use `factory/bin/job` for all state mutations — no exceptions.
3. Use `factory/bin/run-agent` to dispatch sub-agents.
4. Never skip the SKILL.md dynamic routing rules.

---

## Mandatory Invariants

These rules apply to **every agent in every session** in this repository.
Violating them corrupts job state.

### 1. Single-Writer State Machine

`factory/jobs/<job-id>/job.json` is the canonical state store for every job.

**ONLY `factory/bin/job` may write this file.**

- ✅ `factory/bin/job advance <job-id> <stage>`
- ✅ `factory/bin/job feedback <job-id> "<message>"`
- ✅ `factory/bin/job metrics <job-id> <stage> <in> <out> <sec>`
- ❌ `jq ... > factory/jobs/<job-id>/job.json`  ← **FORBIDDEN**
- ❌ `echo '{"status":"done"}' > job.json`      ← **FORBIDDEN**
- ❌ Direct JSON editing with any tool           ← **FORBIDDEN**

### 2. Worktree Isolation

Every job has its own isolated Git worktree at `../worktrees/<job-id>` and
its own port assigned in `job.json`.

- Agents **MUST** make all file changes inside `$WORKTREE`.
- Agents **MUST NOT** modify files in the main repository worktree during
  an active factory job.
- Dev servers **MUST** be started only on the port in `job.json`.
- Never reuse a port from another active job.

```bash
# Correct — always read worktree and port from job.json
WORKTREE="$(jq -r '.worktree' factory/jobs/<job-id>/job.json)"
PORT="$(jq -r '.port' factory/jobs/<job-id>/job.json)"
```

### 3. No Out-of-Band Merges

- Only the **Approver Agent** (`approver.md`) may call `gh pr merge`.
- Never merge a factory PR manually from an agent session without going
  through the approval stage.
- Never call `git push` from inside a worktree except inside the Builder Agent.

### 4. Stage Machine Fidelity

Always use `factory/bin/job advance` to change job status.
Allowed transitions:

```
intake → spec → build → gate → review → approve → done
                                                 → needs-human
                                                 → rejected
```

The CLI enforces these transitions. If `advance` fails, the transition is
invalid — do not work around it.

### 5. Rework Round Enforcement

Before re-dispatching a builder after reviewer `CHANGES`:
```bash
ROUNDS="$(jq -r '.rework_rounds' factory/jobs/<job-id>/job.json)"
MAX="$(jq -r '.max_rework_rounds' factory/jobs/<job-id>/job.json)"
# If ROUNDS >= MAX → advance to needs-human, do NOT redispatch builder
```

---

## Dynamic Routing Rules (apply every time reviewers are dispatched)

| Condition | Reviewers dispatched |
|-----------|---------------------|
| Risk = `LOW` | `reviewer-code` only (skip security) |
| Risk = `MEDIUM` | `reviewer-code` + `reviewer-security` |
| Risk = `HIGH` | `reviewer-code` (reasoning tier) + `reviewer-security` |
| UI files in diff | Add `reviewer-ux` + `reviewer-ui` to the above |

> UI files = any file matching `\.(tsx?|jsx?|css|scss|html|svelte|vue)$`
> in the `git diff main...HEAD --name-only` output from the worktree.

---

## Skill Discovery

When `/factory` commands are received or when you need to orchestrate a
pipeline stage, **always read** the skill file before acting:

```
.agent/skills/factory/SKILL.md
```

Role prompts are located at:
```
.agent/skills/factory/agents/<role>.md
```

Available roles: `intake`, `spec-writer`, `builder`, `reviewer-code`,
`reviewer-ux`, `reviewer-ui`, `reviewer-security`, `approver`

---

## Safety Rules for Agents in This Repository

1. **Never commit secrets.** Environment variables, API keys, tokens, and
   passwords must never appear in committed files.

2. **Never modify CI configuration** (`factory/checks.sh`, `.github/workflows/`)
   as a side effect of a factory job. Those are infrastructure; they require a
   dedicated, human-approved PR.

3. **Never delete `factory/jobs/` contents.** Use `factory/bin/job cleanup`
   which performs safe removal after confirming the job is terminal.

4. **Never push directly to `main`.** All changes go through a factory branch
   and are merged via PR by the approver.

5. **Ask before bypassing.** If you believe a rule must be bypassed for a
   specific reason, explain why and ask the user to confirm explicitly before
   proceeding.

---

## Quick Reference — Key Files

| Path | Purpose |
|------|---------|
| `factory/config.json` | Pipeline configuration (concurrency, ports, model tiers) |
| `factory/bin/job` | **Only** writer of `job.json`; all state transitions |
| `factory/bin/run-agent` | Dispatches role sub-agents (Antigravity or headless) |
| `factory/checks.sh` | Deterministic CI gate; exits non-zero on any failure |
| `.agent/skills/factory/SKILL.md` | Full control-loop definition and routing rules |
| `.agent/skills/factory/agents/` | Role prompt directory |
| `factory/jobs/<id>/job.json` | Per-job canonical state (git-ignored) |

---

## Getting Started

```bash
# See open issues with the factory label
factory/bin/job queue

# Process issue #42 through the full pipeline
# (then follow the prompts in SKILL.md)
/factory run 42

# Check status of all active jobs
factory/bin/job list | jq '[.[] | {id, status, risk, rework_rounds}]'

# View a specific job
factory/bin/job status factory-42-abc1234
```
