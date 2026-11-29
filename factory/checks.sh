#!/usr/bin/env bash
# =============================================================================
# factory/checks.sh  —  Deterministic CI gate for Software Factory jobs
#
# Runs linting, type-checking, unit tests, and build verification for
# whatever toolchain exists in the target directory.  Exits non-zero as
# soon as any check fails.
#
# Usage:
#   factory/checks.sh                        # check current directory
#   WORKTREE=/path/to/worktree factory/checks.sh  # check a specific worktree
#   factory/checks.sh --self                 # validate factory's own files only
#
# Environment:
#   WORKTREE      Path to the Git worktree to check (default: $PWD)
#   FACTORY_ROOT  Path to the factory/ directory (auto-detected)
#   SKIP_BUILD    Set to 1 to skip build steps (lint + test only)
#   SKIP_TESTS    Set to 1 to skip test steps (lint + build only)
#   VERBOSE       Set to 1 for extra output
# =============================================================================
set -euo pipefail

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FACTORY_ROOT="$(cd "$SCRIPT_DIR" && pwd)"
TARGET="${WORKTREE:-$PWD}"
SKIP_BUILD="${SKIP_BUILD:-0}"
SKIP_TESTS="${SKIP_TESTS:-0}"
VERBOSE="${VERBOSE:-0}"
SELF_ONLY=0

[[ "${1:-}" == "--self" ]] && SELF_ONLY=1

# ---------------------------------------------------------------------------
# Logging helpers
# ---------------------------------------------------------------------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
PASS_COUNT=0; FAIL_COUNT=0; SKIP_COUNT=0

section() { echo -e "\n${CYAN}━━━ $* ━━━${NC}"; }
pass()    { echo -e "  ${GREEN}✔${NC} $*"; (( PASS_COUNT++ )) || true; }
fail()    { echo -e "  ${RED}✘${NC} $*"; (( FAIL_COUNT++ )) || true; }
skip()    { echo -e "  ${YELLOW}–${NC} $* (skipped)"; (( SKIP_COUNT++ )) || true; }
vlog()    { [[ "$VERBOSE" == "1" ]] && echo "    $*" || true; }

run_check() {
  # run_check <label> <cmd...>
  local label="$1"; shift
  vlog "Running: $*"
  if "$@" 2>&1 | (( VERBOSE )) && cat || grep -E '(error|Error|ERROR|warning|WARN|FAIL|✘)' || true; then
    pass "$label"
    return 0
  else
    fail "$label"
    return 1
  fi
}

# Run a command, capture output, fail loudly on non-zero exit
check() {
  local label="$1"; shift
  local out
  if out="$("$@" 2>&1)"; then
    pass "$label"
    [[ "$VERBOSE" == "1" ]] && echo "$out" | sed 's/^/    /'
    return 0
  else
    fail "$label"
    echo "$out" | sed 's/^/    /'
    return 1
  fi
}

# ---------------------------------------------------------------------------
# 1. Factory self-checks  (always run — factory infrastructure must be valid)
# ---------------------------------------------------------------------------
section "Factory Self-Checks"

# config.json is valid JSON with required keys
check "config.json is valid JSON" \
  jq -e 'has("concurrency") and has("label") and has("stages") and has("models")' \
  "$FACTORY_ROOT/config.json"

# All bash scripts in factory/bin pass syntax check
for script in "$FACTORY_ROOT"/bin/*; do
  [[ -f "$script" ]] || continue
  head -1 "$script" | grep -qE '(bash|sh)' || continue
  check "bash syntax: $(basename "$script")" bash -n "$script"
done

# factory/bin/job is executable
if [[ -x "$FACTORY_ROOT/bin/job" ]]; then
  pass "factory/bin/job is executable"
else
  fail "factory/bin/job is not executable"
fi

# factory/bin/run-agent is executable (if present)
if [[ -f "$FACTORY_ROOT/bin/run-agent" ]]; then
  if [[ -x "$FACTORY_ROOT/bin/run-agent" ]]; then
    pass "factory/bin/run-agent is executable"
  else
    fail "factory/bin/run-agent is not executable"
  fi
fi

[[ "$SELF_ONLY" == "1" ]] && {
  section "Summary (self-check mode)"
  echo -e "  ${GREEN}PASS: $PASS_COUNT${NC}  ${RED}FAIL: $FAIL_COUNT${NC}  ${YELLOW}SKIP: $SKIP_COUNT${NC}"
  [[ "$FAIL_COUNT" -eq 0 ]] && exit 0 || exit 1
}

# ---------------------------------------------------------------------------
# 2. Detect toolchain in TARGET
# ---------------------------------------------------------------------------
section "Toolchain Detection  →  $TARGET"
cd "$TARGET"

HAS_NODE=0; HAS_PYTHON=0; HAS_RUST=0; HAS_GO=0; HAS_MAKE=0; HAS_SHELL=0
HAS_ESLINT=0; HAS_PRETTIER=0; HAS_RUFF=0; HAS_MYPY=0; HAS_PYRIGHT=0
HAS_JEST=0; HAS_PYTEST=0; HAS_VITEST=0; HAS_CARGO_TEST=0; HAS_GO_TEST=0
HAS_TSC=0; HAS_NEXT=0

[[ -f "package.json" || -f "package-lock.json" || -f "yarn.lock" || -f "pnpm-lock.yaml" ]] && HAS_NODE=1
[[ -f "pyproject.toml" || -f "setup.py" || -f "requirements.txt" || -f "setup.cfg" ]]      && HAS_PYTHON=1
[[ -f "Cargo.toml" ]]  && HAS_RUST=1
[[ -f "go.mod" ]]      && HAS_GO=1
[[ -f "Makefile" || -f "GNUmakefile" ]] && HAS_MAKE=1

if [[ "$HAS_NODE" == "1" ]]; then
  [[ -f "node_modules/.bin/eslint"   || "$(command -v eslint   2>/dev/null)" ]] && HAS_ESLINT=1
  [[ -f "node_modules/.bin/prettier" || "$(command -v prettier 2>/dev/null)" ]] && HAS_PRETTIER=1
  [[ -f "node_modules/.bin/jest"     || "$(command -v jest     2>/dev/null)" ]] && HAS_JEST=1
  [[ -f "node_modules/.bin/vitest"   || "$(command -v vitest   2>/dev/null)" ]] && HAS_VITEST=1
  [[ -f "node_modules/.bin/tsc"      || "$(command -v tsc      2>/dev/null)" ]] && HAS_TSC=1
  [[ -f "node_modules/.bin/next"     || "$(command -v next     2>/dev/null)" ]] && HAS_NEXT=1
  # Check scripts in package.json
  local_has() { jq -re ".scripts[\"$1\"] // empty" package.json &>/dev/null; }
fi

if [[ "$HAS_PYTHON" == "1" ]]; then
  command -v ruff    &>/dev/null && HAS_RUFF=1
  command -v mypy    &>/dev/null && HAS_MYPY=1
  command -v pyright &>/dev/null && HAS_PYRIGHT=1
  command -v pytest  &>/dev/null && HAS_PYTEST=1
fi

# Detect shell scripts to lint
SHELL_SCRIPTS=()
while IFS= read -r -d '' f; do
  SHELL_SCRIPTS+=("$f")
done < <(find . -not -path './.git/*' -not -path './node_modules/*' \
  -type f \( -name '*.sh' -o -name '*.bash' \) -print0 2>/dev/null)
# Also detect shebanged scripts without extensions
while IFS= read -r -d '' f; do
  head -1 "$f" 2>/dev/null | grep -qE '^#!.*(ba)?sh' && SHELL_SCRIPTS+=("$f")
done < <(find . -not -path './.git/*' -not -path './node_modules/*' \
  -maxdepth 4 -type f -not -name '*.*' -print0 2>/dev/null)
[[ ${#SHELL_SCRIPTS[@]} -gt 0 ]] && HAS_SHELL=1

echo "  Node:   $HAS_NODE  |  Python: $HAS_PYTHON  |  Rust: $HAS_RUST  |  Go: $HAS_GO"
echo "  Make:   $HAS_MAKE  |  Shell:  $HAS_SHELL"
if [[ "$HAS_NODE" == "1" ]]; then
  echo "  ESLint: $HAS_ESLINT | Prettier: $HAS_PRETTIER | TSC: $HAS_TSC | Jest: $HAS_JEST | Vitest: $HAS_VITEST"
fi
if [[ "$HAS_PYTHON" == "1" ]]; then
  echo "  Ruff:   $HAS_RUFF | Mypy: $HAS_MYPY | Pyright: $HAS_PYRIGHT | Pytest: $HAS_PYTEST"
fi

DETECTED_ANY=0
for flag in HAS_NODE HAS_PYTHON HAS_RUST HAS_GO HAS_MAKE HAS_SHELL; do
  [[ "${!flag}" == "1" ]] && DETECTED_ANY=1 && break
done

if [[ "$DETECTED_ANY" == "0" ]]; then
  echo -e "  ${YELLOW}No toolchain detected — only factory self-checks were run.${NC}"
fi

# ---------------------------------------------------------------------------
# 3. Shell script linting
# ---------------------------------------------------------------------------
if [[ "$HAS_SHELL" == "1" ]] && command -v shellcheck &>/dev/null; then
  section "Shell Linting (shellcheck)"
  for f in "${SHELL_SCRIPTS[@]}"; do
    check "shellcheck: $(basename "$f")" shellcheck -S warning "$f"
  done
elif [[ "$HAS_SHELL" == "1" ]]; then
  section "Shell Linting (bash -n fallback)"
  for f in "${SHELL_SCRIPTS[@]}"; do
    check "bash -n: $(basename "$f")" bash -n "$f"
  done
fi

# ---------------------------------------------------------------------------
# 4. Node / JavaScript / TypeScript checks
# ---------------------------------------------------------------------------
if [[ "$HAS_NODE" == "1" ]]; then

  # Install deps if node_modules missing
  if [[ ! -d "node_modules" ]]; then
    section "Installing Node dependencies"
    if [[ -f "pnpm-lock.yaml" ]] && command -v pnpm &>/dev/null; then
      check "pnpm install --frozen-lockfile" pnpm install --frozen-lockfile
    elif [[ -f "yarn.lock" ]] && command -v yarn &>/dev/null; then
      check "yarn install --frozen-lockfile" yarn install --frozen-lockfile
    elif command -v npm &>/dev/null; then
      check "npm ci" npm ci
    else
      fail "No package manager (npm/yarn/pnpm) found"
    fi
  fi

  # Linting
  section "Node Linting"
  if [[ "$HAS_ESLINT" == "1" ]]; then
    if jq -re '.scripts.lint // empty' package.json &>/dev/null; then
      check "npm run lint" npm run lint --if-present
    else
      check "eslint ." npx eslint . --max-warnings 0
    fi
  else
    skip "ESLint (not configured)"
  fi

  if [[ "$HAS_PRETTIER" == "1" ]]; then
    if jq -re '.scripts["format:check"] // empty' package.json &>/dev/null; then
      check "npm run format:check" npm run format:check
    else
      check "prettier --check" npx prettier --check "**/*.{ts,tsx,js,jsx,json,md}" \
        --ignore-path .gitignore 2>/dev/null || skip "prettier --check (no config)"
    fi
  else
    skip "Prettier (not configured)"
  fi

  # Type-checking
  section "Node Type-Checking"
  if [[ "$HAS_TSC" == "1" ]] && [[ -f "tsconfig.json" ]]; then
    check "tsc --noEmit" npx tsc --noEmit
  else
    skip "TypeScript type-check (no tsconfig.json)"
  fi

  # Build
  if [[ "$SKIP_BUILD" != "1" ]]; then
    section "Node Build"
    if jq -re '.scripts.build // empty' package.json &>/dev/null; then
      check "npm run build" npm run build
    elif [[ "$HAS_NEXT" == "1" ]]; then
      check "next build" npx next build
    else
      skip "Build (no build script found)"
    fi
  fi

  # Tests
  if [[ "$SKIP_TESTS" != "1" ]]; then
    section "Node Tests"
    if [[ "$HAS_JEST" == "1" ]]; then
      if jq -re '.scripts.test // empty' package.json &>/dev/null; then
        check "npm test" npm test -- --passWithNoTests
      else
        check "jest" npx jest --passWithNoTests
      fi
    elif [[ "$HAS_VITEST" == "1" ]]; then
      check "vitest run" npx vitest run --passWithNoTests
    else
      skip "Node tests (no jest/vitest configured)"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 5. Python checks
# ---------------------------------------------------------------------------
if [[ "$HAS_PYTHON" == "1" ]]; then

  # Activate venv if present
  for venv_path in .venv venv env; do
    if [[ -f "$venv_path/bin/activate" ]]; then
      # shellcheck disable=SC1090
      source "$venv_path/bin/activate"
      break
    fi
  done

  # Install deps
  if [[ -f "pyproject.toml" ]] && command -v pip &>/dev/null; then
    section "Installing Python dependencies"
    if grep -q '\[tool.uv\]' pyproject.toml 2>/dev/null && command -v uv &>/dev/null; then
      check "uv sync" uv sync
    elif grep -q '\[tool.poetry\]' pyproject.toml 2>/dev/null && command -v poetry &>/dev/null; then
      check "poetry install" poetry install --no-interaction
    else
      check "pip install -e .[dev]" pip install -e ".[dev]" --quiet 2>/dev/null \
        || check "pip install -e ." pip install -e . --quiet
    fi
  elif [[ -f "requirements.txt" ]] && command -v pip &>/dev/null; then
    section "Installing Python requirements"
    check "pip install -r requirements.txt" pip install -r requirements.txt --quiet
  fi

  # Linting
  section "Python Linting"
  if [[ "$HAS_RUFF" == "1" ]]; then
    check "ruff check" ruff check .
    check "ruff format --check" ruff format --check .
  else
    skip "Ruff (not installed)"
    if command -v flake8 &>/dev/null; then
      check "flake8" flake8 .
    fi
  fi

  # Type-checking
  section "Python Type-Checking"
  if [[ "$HAS_MYPY" == "1" ]]; then
    check "mypy" mypy . --ignore-missing-imports
  elif [[ "$HAS_PYRIGHT" == "1" ]]; then
    check "pyright" pyright
  else
    skip "Type-checking (mypy/pyright not installed)"
  fi

  # Tests
  if [[ "$SKIP_TESTS" != "1" ]]; then
    section "Python Tests"
    if [[ "$HAS_PYTEST" == "1" ]]; then
      check "pytest" pytest --tb=short -q
    else
      skip "pytest (not installed)"
      if command -v python &>/dev/null && [[ -d "tests" || -d "test" ]]; then
        check "python -m unittest discover" python -m unittest discover -q
      fi
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 6. Rust checks
# ---------------------------------------------------------------------------
if [[ "$HAS_RUST" == "1" ]] && command -v cargo &>/dev/null; then

  section "Rust Linting"
  check "cargo clippy" cargo clippy -- -D warnings

  if [[ "$SKIP_BUILD" != "1" ]]; then
    section "Rust Build"
    check "cargo build" cargo build
  fi

  if [[ "$SKIP_TESTS" != "1" ]]; then
    section "Rust Tests"
    check "cargo test" cargo test
  fi
fi

# ---------------------------------------------------------------------------
# 7. Go checks
# ---------------------------------------------------------------------------
if [[ "$HAS_GO" == "1" ]] && command -v go &>/dev/null; then

  section "Go Linting"
  check "go vet ./..." go vet ./...
  if command -v golangci-lint &>/dev/null; then
    check "golangci-lint run" golangci-lint run
  fi

  if [[ "$SKIP_BUILD" != "1" ]]; then
    section "Go Build"
    check "go build ./..." go build ./...
  fi

  if [[ "$SKIP_TESTS" != "1" ]]; then
    section "Go Tests"
    check "go test ./..." go test ./... -count=1
  fi
fi

# ---------------------------------------------------------------------------
# 8. Makefile targets (if Makefile present and no other toolchain took over)
# ---------------------------------------------------------------------------
if [[ "$HAS_MAKE" == "1" ]] && command -v make &>/dev/null; then
  section "Make Targets"
  for target in lint test check build; do
    if make -n "$target" &>/dev/null; then
      check "make $target" make "$target"
    fi
  done
fi

# ---------------------------------------------------------------------------
# 9. Summary & exit
# ---------------------------------------------------------------------------
section "Summary"
echo -e "  ${GREEN}PASS: $PASS_COUNT${NC}  ${RED}FAIL: $FAIL_COUNT${NC}  ${YELLOW}SKIP: $SKIP_COUNT${NC}"
echo ""

if [[ "$FAIL_COUNT" -gt 0 ]]; then
  echo -e "${RED}✘  Gate FAILED — $FAIL_COUNT check(s) did not pass.${NC}"
  exit 1
else
  echo -e "${GREEN}✔  Gate PASSED — all checks clean.${NC}"
  exit 0
fi
