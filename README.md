# 🏭 Software Factory - V1

An issue-driven, multi-agent software factory built for **Google Antigravity**. Software Factory autonomously turns GitHub Issues labeled `factory` into tested, verified, and reviewed Pull Requests through a deterministic, auditable multi-agent pipeline.

---

## ⚡ Pipeline Overview

```
GitHub Issue (label: factory)
        │
        ▼
  [Intake Agent]  ── REJECT / CLARIFY ──▶ gh comment + job rejected
        │ ACCEPT (determines LOW | MEDIUM | HIGH risk)
        ▼
  [Spec Writer]
        │ writes acceptance criteria + target files
        ▼
  [Builder Agent] ── BLOCKED ───────────▶ writes decision.md + needs-human
        │ STATUS: READY
        ▼
  [checks.sh Gate] ── FAIL ─────────────▶ triggers feedback & rework loop
        │ PASS
        ▼
  ┌────────────────────────────────────────────────────────┐
  │ Parallel Reviewers (isolated sub-agents)               │
  │  • reviewer-code      (always; reasoning tier on HIGH) │
  │  • reviewer-security  (MEDIUM and HIGH risk only)      │
  │  • reviewer-ux        (browser agent @ localhost:PORT) │
  │  • reviewer-ui        (browser agent @ localhost:PORT) │
  └──────────────────────────┬─────────────────────────────┘
                             │ all PASS (or rework if CHANGES)
                             ▼
                     [Approver Agent]
                             │
            ┌────────────────┴────────────────┐
            ▼                                 ▼
      DECISION: APPROVE                 DECISION: ESCALATE
      (LOW risk, all pass)              (MEDIUM / HIGH risk or blockers)
            │                                 │
     Auto-create & merge PR             Open PR + post review summary
            │                                 │
          done                           needs-human
```

---

## 🏛️ Core Principles & Invariants

1. **Single-Writer State Machine**:
   - `factory/jobs/<job-id>/job.json` is the sole source of truth for job state.
   - **Only** `factory/bin/job` modifies `job.json` (atomic write via temporary swap). No direct manual or script edits permitted.
2. **Worktree & Port Isolation**:
   - Every job runs in an isolated Git worktree (`../worktrees/<job-id>`) checked out to branch `factory/<job-id>`.
   - Each job is assigned a dedicated dev server port (`4100 + issue % 100`) to prevent port collision during concurrent testing and browser reviews.
3. **Project-Adapted Deterministic Gate (`checks.sh`)**:
   - Zero-configuration toolchain probe that automatically detects and runs linting, type-checking, tests, and build verification across Node, Python, Rust, Go, Make, and Shell scripts.
4. **Antigravity Native Browser Agent Reviews**:
   - UX and UI reviewers launch Antigravity's built-in browser agent against `http://localhost:<PORT>` to inspect user flows, responsive layouts, color contrast, and design system fidelity before merging.
5. **Dynamic Review Routing**:
   - `LOW` risk skips security review to minimize cycle times.
   - `HIGH` risk automatically escalates code review to the `reasoning` model tier (`gemini-2.5-pro-thinking`).
   - Rework rounds are strictly capped at `max_rework_rounds` before escalating to human attention.

---

## 📂 Repository Structure

```
.
├── .agent/skills/factory/
│   ├── SKILL.md                 # Antigravity skill definition & control loops
│   └── agents/                  # Specialist role prompts (machine-parseable headers)
│       ├── intake.md            # Evaluates clarity, scope, feasibility & risk tier
│       ├── spec-writer.md       # Generates binary GIVEN/WHEN/THEN acceptance criteria
│       ├── builder.md           # Implements code in isolated worktree & runs gate
│       ├── reviewer-code.md     # Diff inspection & quality verification
│       ├── reviewer-security.md # 8-category security & vulnerability audit
│       ├── reviewer-ux.md       # Browser-agent task completion & flow audits
│       ├── reviewer-ui.md       # Browser-agent responsive & styling checks
│       └── approver.md          # Final merge gating & PR management
├── factory/
│   ├── config.json              # Concurrency, ports, labels, model routing tiers
│   ├── checks.sh                # Deterministic CI gate script (exits non-zero on failure)
│   ├── dashboard.html           # Live polling observability dashboard
│   ├── bin/
│   │   ├── job                  # Sole writer CLI for job lifecycle state transitions
│   │   ├── run-agent            # Sub-agent dispatcher (Antigravity & Headless CLI)
│   │   └── dashboard            # Lightweight local server for dashboard & JSON API
│   └── jobs/                    # Runtime state & stage artifacts (git-ignored)
│       └── <job-id>/
│           ├── job.json         # Canonical job state
│           ├── intake.md        # Intake verdict & risk evaluation
│           ├── spec.md          # Specification & acceptance criteria
│           ├── build.md         # Build report & checks summary
│           ├── review-*.md      # Specialist review outputs
│           └── decision.md      # Final approval decision & PR details
├── AGENTS.md                    # Antigravity session-wide invariant rules
└── .gitignore                   # Ignores jobs/ and .worktrees/
```

---

## 🚀 Quick Start

### Prerequisites
- `git`, `jq`, `gh` (GitHub CLI authenticated)
- Python 3 (or Node.js) for the local dashboard server

### 1. Launch Observability Dashboard
Start the live dashboard to monitor active jobs, rework cycles, costs, and artifacts:
```bash
factory/bin/dashboard
```
Open **`http://localhost:4099`** in your browser.

To check server status or stop it:
```bash
factory/bin/dashboard --status
factory/bin/dashboard --stop
```

### 2. Run Self-Checks
Run the built-in deterministic CI gate to verify repository integrity:
```bash
factory/checks.sh --self
```

---

## 🤖 Antigravity Slash Commands

Once inside an Antigravity agent session in this repository, trigger the factory with standard slash commands:

| Command | Description |
|---|---|
| `/factory run` | Polls open GitHub issues with label `factory` and processes up to `concurrency` in parallel |
| `/factory run <issue-number>` | Runs the full factory pipeline on a specific GitHub issue |
| `/factory approve <job-id>` | Triggers the approver agent on an escalated job |
| `/factory rework <job-id> "<feedback>"` | Records human feedback, resets to `build`, and redispatches the builder |
| `/factory status [job-id]` | Prints live status of all active jobs or a specific job |
| `/factory cleanup <job-id>` | Removes the isolated Git worktree and temporary branch for terminal jobs |

---

## 🛠️ CLI Tools Reference

### `factory/bin/job`
The deterministic state-machine manager:
```bash
# Queue open factory issues
factory/bin/job queue

# Create a job (allocates port, worktree, branch, job.json)
factory/bin/job create 42

# Advance job to next stage
factory/bin/job advance factory-42-abc1234 spec

# Record rework feedback
factory/bin/job feedback factory-42-abc1234 "Button alignment off by 4px"

# Record token usage & timing metrics
factory/bin/job metrics factory-42-abc1234 builder 1500 800 14.2

# Clean up worktree and branch after merge/rejection
factory/bin/job cleanup factory-42-abc1234
```

### `factory/bin/run-agent`
Dispatches roles via Antigravity Agent Manager or Headless CLI:
```bash
# Antigravity Agent Manager dispatch (default)
factory/bin/run-agent intake factory-42-abc1234

# Headless batch execution (for overnight or unattended runs)
factory/bin/run-agent --mode headless --cli gemini builder factory-42-abc1234

# Dry-run inspection
factory/bin/run-agent --dry-run reviewer-code factory-42-abc1234
```

---

## ⚙️ Configuration (`factory/config.json`)

```json
{
  "concurrency": 3,
  "max_rework_rounds": 2,
  "base_port": 4100,
  "label": "factory",
  "models": {
    "intake": "fast",
    "spec": "standard",
    "builder": "standard",
    "reviewer_code": "standard",
    "reviewer_ux": "fast",
    "reviewer_ui": "fast",
    "reviewer_security": "standard",
    "approver": "reasoning"
  },
  "model_tiers": {
    "fast": "gemini-2.0-flash",
    "standard": "gemini-2.5-pro",
    "reasoning": "gemini-2.5-pro-thinking"
  }
}
```

---

## 📄 License
[MIT](file:///Users/shiva/Documents/Projects/Software%20Factory/Software%20factory/LICENSE)
