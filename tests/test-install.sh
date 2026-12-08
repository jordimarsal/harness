#!/usr/bin/env bash
# tests/test-install.sh — End-to-end tests for init.sh installer
#
# Usage: ./tests/test-install.sh
# Verifies both installation modes (claude / opencode), the harness/ layout,
# the interactive prompt, reinstall refusal, and the copied verify script.

set -u

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
INIT="$REPO_DIR/init.sh"

PASS=0
FAIL=0
TMP_ROOT=""
FAILED_NAMES=()

# ── Assertion helpers ──────────────────────────────────
assert_file() {  # assert_file <name> <path>
  if [ -f "$2" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1: missing file $2")
    echo "    FAIL: expected file $2"
  fi
}

assert_no_file() {  # assert_no_file <name> <path>
  if [ ! -e "$2" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1: file $2 should not exist")
    echo "    FAIL: file $2 should not exist"
  fi
}

assert_dir() {  # assert_dir <name> <path>
  if [ -d "$2" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1: missing dir $2")
    echo "    FAIL: expected dir $2"
  fi
}

assert_grep() {  # assert_grep <name> <pattern> <file>
  if grep -q "$2" "$3" 2>/dev/null; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1: pattern '$2' not in $3")
    echo "    FAIL: pattern '$2' not found in $3"
  fi
}

assert_executable() {  # assert_executable <name> <path>
  if [ -x "$2" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1: $2 not executable")
    echo "    FAIL: $2 is not executable"
  fi
}

assert_count() {  # assert_count <name> <pattern> <file> <expected-count>
  local got
  got=$(grep -c "$2" "$3" 2>/dev/null || true)
  if [ "$got" -eq "$4" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1: expected $4 of '$2' in $3, got $got")
    echo "    FAIL: '$2' appears $got times in $3 (expected $4)"
  fi
}

assert_no_dir() {  # assert_no_dir <name> <path>
  if [ ! -d "$2" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1: dir $2 should not exist")
    echo "    FAIL: dir $2 should not exist"
  fi
}

assert_no_grep() {  # assert_no_grep <name> <pattern> <file>
  if ! grep -q "$2" "$3" 2>/dev/null; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1: pattern '$2' should not be in $3")
    echo "    FAIL: pattern '$2' found in $3 (expected absent)"
  fi
}

expect_exit() {  # expect_exit <name> <expected-code> <workdir> <cmd…>
  local label="$1" want="$2" dir="$3" code=0
  shift 3
  (cd "$dir" && "$@" >/dev/null 2>&1) || code=$?
  if [ "$code" -eq "$want" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$label: exit $code, expected $want")
    echo "    FAIL: expected exit $want, got $code"
  fi
}

# ── Shared layout assertions (everything except docs/ under harness/) ──
assert_harness_layout() {  # assert_harness_layout <test-name> <project-dir>
  local t="$1" d="$2"
  assert_dir "$t" "$d/harness"
  assert_file "$t" "$d/harness/CHECKPOINTS.md"
  assert_file "$t" "$d/harness/feature_list.json"
  assert_executable "$t" "$d/harness/init.sh"
  assert_file "$t" "$d/harness/progress/current.md"
  assert_file "$t" "$d/harness/progress/history.md"
  assert_dir "$t" "$d/harness/specs"
  # docs/ stays at project root
  assert_file "$t" "$d/docs/architecture.md"
  assert_file "$t" "$d/docs/conventions.md"
  assert_file "$t" "$d/docs/specs.md"
  assert_file "$t" "$d/docs/verification.md"
  # nothing leaked to root
  assert_no_file "$t" "$d/CHECKPOINTS.md"
  assert_no_file "$t" "$d/feature_list.json"
  assert_no_file "$t" "$d/init.sh"
  assert_no_file "$t" "$d/progress"
  assert_no_file "$t" "$d/specs"
  assert_file "$t" "$d/HARNESS.md"
  assert_grep "$t" "^## Next" "$d/HARNESS.md"
}

new_project() {  # new_project <name> — echoes the created dir
  local d="$TMP_ROOT/$1"
  mkdir -p "$d"
  echo "$d"
}

path_without() {  # path_without <tool> — echo $PATH minus directories providing <tool>
  local tool="$1" out="" oldIFS="$IFS" d
  IFS=':'
  for d in $PATH; do
    [ -x "$d/$tool" ] && continue
    out="${out:+$out:}$d"
  done
  IFS="$oldIFS"
  printf '%s' "$out"
}

hermetic_bin() {  # hermetic_bin — echo a PATH with ONLY the tools the harness
  # scripts need. Stripping go from $PATH (path_without) is not enough on
  # hosted runners: they ship /usr/bin/go, and /usr/bin also owns bash, grep,
  # mktemp… (merged-usr makes /bin the same directory) — stripping go guts
  # the very toolchain the scripts run on (exit 127, empty reports).
  local stub="$TMP_ROOT/hermetic-bin" tool
  mkdir -p "$stub"
  for tool in bash git grep sed awk mktemp tail head cat rm tr cp mv ln chmod \
              basename date dirname env find id mkdir rmdir sort python3; do
    command -v "$tool" >/dev/null 2>&1 || {
      echo "hermetic_bin: host is missing core tool '$tool'" >&2
      return 1
    }
    ln -sf "$(command -v "$tool")" "$stub/$tool"
  done
  printf '%s' "$stub"
}

run_test() {  # run_test <name> — echoes header
  echo ""
  echo "=== $1 ==="
}

# ── Tests ──────────────────────────────────────────────

test_hybrid_opencode() {
  local t="hybrid install renders the hybrid workflow and persists it (opencode)"
  run_test "$t"
  local d; d=$(new_project "hybrid-opencode")
  (cd "$d" && "$INIT" --tool=opencode --hybrid >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_harness_layout "$t" "$d"
  assert_grep "$t" "hybrid: one in-session agent, same gates" "$d/AGENTS.md"
  assert_grep "$t" "Evidence rule" "$d/AGENTS.md"
  assert_grep "$t" "Escalate to the full dispatch flow" "$d/AGENTS.md"
  assert_grep "$t" "harness:workflow:start" "$d/AGENTS.md"
  assert_count "$t" "harness:workflow:start" "$d/AGENTS.md" 1
  assert_grep "$t" '"workflow": "hybrid"' "$d/harness/feature_list.json"
  assert_grep "$t" "hybrid" "$d/HARNESS.md"
  assert_grep "$t" "The hybrid variant" "$d/docs/specs.md"
}

test_hybrid_persists_through_update() {
  local t="hybrid survives --update without flags (stored workflow re-applied)"
  run_test "$t"
  local d; d=$(new_project "hybrid-update")
  (cd "$d" && "$INIT" --tool=opencode --hybrid >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  (cd "$d" && "$INIT" --update >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: update failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "hybrid: one in-session agent, same gates" "$d/AGENTS.md"
  assert_grep "$t" '"workflow": "hybrid"' "$d/harness/feature_list.json"
}

test_hybrid_switch_back_to_full() {
  local t="--update --workflow=full switches the entry file back to the dispatch flow"
  run_test "$t"
  local d; d=$(new_project "hybrid-to-full")
  (cd "$d" && "$INIT" --tool=opencode --hybrid >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  (cd "$d" && "$INIT" --update --workflow=full >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: update failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "## 4. Workflow (SDD — mandatory for all features)" "$d/AGENTS.md"
  assert_no_grep "$t" "one in-session agent" "$d/AGENTS.md"
  assert_grep "$t" '"workflow": "full"' "$d/harness/feature_list.json"
  assert_count "$t" "harness:workflow:start" "$d/AGENTS.md" 1
}

test_hybrid_claude() {
  local t="hybrid install renders the solo full-cycle role (claude)"
  run_test "$t"
  local d; d=$(new_project "hybrid-claude")
  (cd "$d" && "$INIT" --tool=claude --hybrid >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "Mandatory role: solo full-cycle (hybrid workflow)" "$d/CLAUDE.md"
  assert_grep "$t" "Evidence rule" "$d/CLAUDE.md"
  assert_grep "$t" "## Stack: Generic" "$d/CLAUDE.md"
  assert_no_grep "$t" "always.*act as the .leader. subagent" "$d/CLAUDE.md"
  assert_grep "$t" '"workflow": "hybrid"' "$d/harness/feature_list.json"
}

test_hybrid_invalid_workflow_rejected() {
  local t="invalid --workflow value aborts the install"
  run_test "$t"
  local d; d=$(new_project "hybrid-bogus")
  if (cd "$d" && "$INIT" --tool=opencode --workflow=bogus >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh accepted --workflow=bogus")
    return
  fi
  PASS=$((PASS + 1))
  assert_no_file "$t" "$d/AGENTS.md"
  assert_no_dir "$t" "$d/harness"
}

test_project_block_fresh_install_empty() {
  local t="fresh install ships an empty marked project block"
  run_test "$t"
  local d; d=$(new_project "projblock-fresh")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "harness:project:start" "$d/AGENTS.md"
  assert_grep "$t" "harness:project:end" "$d/AGENTS.md"
}

test_project_block_preserved_on_update() {
  local t="--update preserves project-block content verbatim (opencode + claude)"
  run_test "$t"
  local d; d=$(new_project "projblock-update")
  (cd "$d" && "$INIT" --tool=opencode --hybrid >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  # Simulate project-owned additions inside the marked block.
  python3 - "$d/AGENTS.md" <<'PY'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read()
s, e = "<!-- harness:project:start -->", "<!-- harness:project:end -->"
t = t.replace(e, "\n## 0. Project mandate\n\nRead CONTRACTS.md before any work.\n" + e, 1)
open(p, "w", encoding="utf-8").write(t)
PY
  (cd "$d" && "$INIT" --update >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: update failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "Read CONTRACTS.md before any work" "$d/AGENTS.md"
  assert_grep "$t" "hybrid: one in-session agent, same gates" "$d/AGENTS.md"
  assert_count "$t" "harness:project:start" "$d/AGENTS.md" 1

  local dc; dc=$(new_project "projblock-claude")
  (cd "$dc" && "$INIT" --tool=claude >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: claude install failed"); return
  }
  python3 - "$dc/CLAUDE.md" <<'PY'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read()
s, e = "<!-- harness:project:start -->", "<!-- harness:project:end -->"
t = t.replace(e, "\nProject rule: run bash scripts/check.sh before any commit.\n" + e, 1)
open(p, "w", encoding="utf-8").write(t)
PY
  (cd "$dc" && "$INIT" --update >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: claude update failed"); return
  }
  assert_grep "$t" "bash scripts/check.sh before any commit" "$dc/CLAUDE.md"
}

test_project_block_no_backup_noise() {
  local t="--update with project-block-only edits creates no harness/backup"
  run_test "$t"
  local d; d=$(new_project "projblock-silent")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  python3 - "$d/AGENTS.md" <<'PY'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read()
# the leading blank line mimics a real heredoc append — blank-line runs
# around the managed blocks must not read as a customization
t = t.replace("<!-- harness:project:end -->",
              "\nMap row: js/ — application code.\n<!-- harness:project:end -->", 1)
open(p, "w", encoding="utf-8").write(t)
PY
  (cd "$d" && "$INIT" --update >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: update failed"); return
  }
  PASS=$((PASS + 1))
  assert_no_dir "$t" "$d/harness/backup"
  assert_grep "$t" "js/ — application code" "$d/AGENTS.md"
}

test_project_block_outside_edits_backed_up() {
  local t="edits outside the managed blocks are still treated as customizations"
  run_test "$t"
  local d; d=$(new_project "projblock-outside")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  printf '\nMy own stray note.\n' >> "$d/AGENTS.md"
  (cd "$d" && "$INIT" --update >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: update failed"); return
  }
  PASS=$((PASS + 1))
  assert_dir "$t" "$d/harness/backup"
  assert_no_grep "$t" "My own stray note" "$d/AGENTS.md"
  local backup_dir; backup_dir=$(find "$d/harness/backup" -mindepth 1 -maxdepth 1 -type d | sort | head -n 1)
  assert_grep "$t" "My own stray note" "$backup_dir/AGENTS.md"
}

test_claude_mode_typescript() {
  local t="claude mode installs CLAUDE.md + .claude at root, rest in harness/"
  run_test "$t"
  local d; d=$(new_project "claude-ts")
  touch "$d/tsconfig.json"
  (cd "$d" && "$INIT" --tool=claude >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/CLAUDE.md"
  assert_grep "$t" "Stack: TypeScript" "$d/CLAUDE.md"
  assert_grep "$t" "harness/feature_list.json" "$d/CLAUDE.md"
  for a in leader spec-author implementer reviewer; do
    assert_file "$t" "$d/.claude/agents/$a.md"
  done
  assert_file "$t" "$d/.claude/settings.json"
  assert_grep "$t" "npx --no-install vitest run" "$d/.claude/settings.json"
  assert_harness_layout "$t" "$d"
  assert_no_file "$t" "$d/AGENTS.md"
  assert_no_file "$t" "$d/.opencode"
  assert_no_file "$t" "$d/opencode.json"
}

test_opencode_mode_generic() {
  local t="opencode mode installs AGENTS.md + .opencode at root, rest in harness/"
  run_test "$t"
  local d; d=$(new_project "opencode-generic")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/AGENTS.md"
  assert_grep "$t" "harness/feature_list.json" "$d/AGENTS.md"
  assert_grep "$t" "harness/init.sh" "$d/AGENTS.md"
  for a in leader spec-author implementer reviewer; do
    assert_file "$t" "$d/.opencode/agent/$a.md"
  done
  assert_file "$t" "$d/opencode.json"
  assert_harness_layout "$t" "$d"
  assert_no_file "$t" "$d/CLAUDE.md"
  assert_no_file "$t" "$d/.claude"
}

test_interactive_prompt() {
  local t="interactive prompt accepts 'o' for opencode"
  run_test "$t"
  local d; d=$(new_project "interactive-o")
  (cd "$d" && printf 'o\n' | HARNESS_FORCE_TTY=1 "$INIT" >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/AGENTS.md"
  assert_file "$t" "$d/opencode.json"

  local t2="interactive prompt accepts 'c' for claude"
  run_test "$t2"
  d=$(new_project "interactive-c")
  (cd "$d" && printf 'c\n' | HARNESS_FORCE_TTY=1 "$INIT" >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t2: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t2" "$d/CLAUDE.md"
  assert_file "$t2" "$d/.claude/settings.json"
}

test_invalid_tool_rejected() {
  local t="invalid --tool value is rejected"
  run_test "$t"
  local d; d=$(new_project "invalid-tool")
  if (cd "$d" && "$INIT" --tool=vim >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: should exit non-zero")
    echo "    FAIL: init.sh accepted --tool=vim"
  else
    PASS=$((PASS + 1))
  fi
}

test_interactive_module_menu() {
  local t="interactive menu lists every module; empty answers install none"
  run_test "$t"
  local d; d=$(new_project "interactive-menu")
  local out
  out="$(cd "$d" && printf 'o\n\n\n' | HARNESS_FORCE_TTY=1 "$INIT" 2>&1)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  printf '%s\n' "$out" > "$d/init-output.txt"
  for m in architecture-catalog clarity decision-memory gauntlet iterative-refinement log-reader project-scanner security-audit sonarqube performance-benchmarks wekan-tickets vertical-slices; do
    assert_grep "$t" "$m" "$d/init-output.txt"
  done
  assert_grep "$t" "Audit level" "$d/init-output.txt"
  assert_grep "$t" '"modules": \[\]' "$d/harness/feature_list.json"
  assert_grep "$t" '"audit_level": "basic"' "$d/harness/feature_list.json"
  assert_file "$t" "$d/harness/tools/validate-feature-list.py"
  assert_no_file "$t" "$d/harness/tools/scan.py"

  local t2="interactive menu accepts module selection by number"
  run_test "$t2"
  d=$(new_project "interactive-select")
  # menu order is the alphabetical module dir order; 1 = architecture-catalog
  out="$(cd "$d" && printf 'o\n1,99\n\n' | HARNESS_FORCE_TTY=1 "$INIT" 2>&1)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t2: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  printf '%s\n' "$out" > "$d/init-output.txt"
  assert_file "$t2" "$d/docs/architecture-options.md"
  assert_grep "$t2" '"architecture-catalog"' "$d/harness/feature_list.json"
  assert_grep "$t2" "Ignoring invalid module number" "$d/init-output.txt"

  local t3="interactive audit level prompt accepts standard"
  run_test "$t3"
  d=$(new_project "interactive-audit")
  (cd "$d" && printf 'o\n\n\n2\n' | HARNESS_FORCE_TTY=1 "$INIT" >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t3: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t3" '"audit_level": "standard"' "$d/harness/feature_list.json"
}

test_reinstall_refused() {
  local t="reinstall is refused when harness exists"
  run_test "$t"
  local d; d=$(new_project "reinstall")
  (cd "$d" && "$INIT" --tool=claude >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: first install failed"); return
  }
  if (cd "$d" && "$INIT" --tool=claude >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: second install should fail")
    echo "    FAIL: reinstall was allowed"
  else
    PASS=$((PASS + 1))
  fi
}

test_verify_script_runs() {
  local t="copied harness/init.sh verification passes with tests / fail-closed without"
  run_test "$t"
  local d; d=$(new_project "verify")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  # Without a test framework, the gate must fail closed (audit fix)
  if (cd "$d" && ./harness/init.sh >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: harness/init.sh should fail closed without tests")
    echo "    FAIL: gate attested green without running tests"
  else
    PASS=$((PASS + 1))
  fi
  # With a test framework that passes, the gate must succeed
  mkdir -p "$d/tests"
  cat > "$d/tests/test_ok.py" <<'PYT'
def test_ok():
    assert True
PYT
  # Skip if python3/pytest unavailable
  command -v python3 >/dev/null 2>&1 || return 0
  pip3 install -q pytest 2>/dev/null || true
  if python3 -m pytest --version >/dev/null 2>&1; then
    if (cd "$d" && ./harness/init.sh >/dev/null 2>&1); then
      PASS=$((PASS + 1))
    else
      FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: harness/init.sh failed with passing tests")
      echo "    FAIL: gate should pass with green tests"
    fi
  fi
}

test_python_stack() {
  local t="python stack installs pytest commands and quality-gate criteria"
  run_test "$t"
  local d; d=$(new_project "python-stack")
  touch "$d/requirements.txt"
  # PATH without uv: exercises the documented python3 fallback deterministically
  # (the host running the suite may or may not have uv installed).
  (cd "$d" && PATH="$(path_without uv)" "$INIT" --tool=claude >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/CLAUDE.md"
  assert_grep "$t" "python3 -m pytest" "$d/.claude/settings.json"
  assert_grep "$t" "Stack: Python" "$d/CLAUDE.md"
  assert_grep "$t" "ruff" "$d/CLAUDE.md"
  assert_grep "$t" "black" "$d/CLAUDE.md"
  assert_grep "$t" "mypy" "$d/CLAUDE.md"
  assert_grep "$t" "pytest" "$d/CLAUDE.md"
  assert_grep "$t" "region " "$d/CLAUDE.md"
  if grep -q "unittest" "$d/.claude/settings.json"; then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: settings.json still references unittest")
    echo "    FAIL: settings.json still references unittest"
  else
    PASS=$((PASS + 1))
  fi
}

test_python_uv_default() {
  local t="python installs default to uv; --no-uv keeps python3/pytest"
  run_test "$t"
  local stub; stub="$TMP_ROOT/uv-stub-bin"
  mkdir -p "$stub"
  printf '#!/usr/bin/env sh\nexit 0\n' > "$stub/uv"
  chmod +x "$stub/uv"

  # Default with uv on PATH: uv commands land in the tool config.
  local d; d=$(new_project "python-uv")
  touch "$d/pyproject.toml"
  (cd "$d" && PATH="$stub:$PATH" "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: uv install failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "uv run pytest tests" "$d/opencode.json"
  assert_grep "$t" "uv build" "$d/opencode.json"
  assert_grep "$t" 'Tooling goes through \*\*uv\*\*' "$d/docs/conventions.md"

  # --no-uv wins even with uv on PATH: plain interpreter commands.
  local d2; d2=$(new_project "python-nouv")
  touch "$d2/requirements.txt"
  (cd "$d2" && PATH="$stub:$PATH" "$INIT" --tool=claude --no-uv >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --no-uv install failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "python3 -m pytest" "$d2/.claude/settings.json"
  assert_no_grep "$t" "uv run" "$d2/.claude/settings.json"
}

test_go_stack() {
  local t="go stack installs test/build commands and conventions chunk"
  run_test "$t"
  local d; d=$(new_project "go-stack")
  touch "$d/go.mod"
  # Hermetic PATH (no go anywhere): deterministic warn path — commands are
  # written as-is, the missing toolchain is surfaced (no fallback runner
  # exists for Go).
  local p; p="$(hermetic_bin)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: hermetic bin incomplete"); return
  }
  (cd "$d" && PATH="$p" "$INIT" --tool=opencode > "$d/init-output.txt" 2>&1) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "Detected stack: go" "$d/init-output.txt"
  assert_grep "$t" "go test ./... -race -count=1" "$d/opencode.json"
  assert_grep "$t" "go build \./\.\.\." "$d/opencode.json"
  assert_grep "$t" "go not found on PATH" "$d/init-output.txt"
  # Conventions chunk composed through generate_conventions (R3/R4).
  assert_grep "$t" "## Code quality" "$d/docs/conventions.md"
  assert_grep "$t" "gofmt" "$d/docs/conventions.md"
  assert_grep "$t" "Hexagonal exception" "$d/docs/conventions.md"
  assert_grep "$t" "context.Context" "$d/docs/conventions.md"
  assert_grep "$t" "table-driven" "$d/docs/conventions.md"
  assert_grep "$t" "log/slog" "$d/docs/conventions.md"
}
test_gdscript_stack() {
  local t="gdscript stack installs test/build commands and conventions chunk"
  run_test "$t"
  local d; d=$(new_project "gd-stack")
  touch "$d/project.godot"
  # Hermetic PATH (no godot anywhere): deterministic warn path — commands are
  # written as-is, the missing toolchain is surfaced; the two-tier gate
  # degrades to the engine smoke-load (still needs the binary).
  local p; p="$(hermetic_bin)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: hermetic bin incomplete"); return
  }
  (cd "$d" && PATH="$p" "$INIT" --tool=opencode > "$d/init-output.txt" 2>&1) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "Detected stack: gdscript" "$d/init-output.txt"
  assert_grep "$t" "godot --headless --path . --quit" "$d/opencode.json"
  assert_grep "$t" "godot not found on PATH" "$d/init-output.txt"
  # Conventions chunk composed through generate_conventions (R3/R4).
  assert_grep "$t" "## Code quality" "$d/docs/conventions.md"
  assert_grep "$t" "gdformat" "$d/docs/conventions.md"
  assert_grep "$t" "GdUnitTestSuite" "$d/docs/conventions.md"
  assert_grep "$t" "push_error" "$d/docs/conventions.md"
  assert_grep "$t" "strings.csv" "$d/docs/conventions.md"
  assert_grep "$t" "balance.json" "$d/docs/conventions.md"
}

test_conventional_commits() {
  local t="conventional commits enforced on every install (any option, even --hybrid)"
  run_test "$t"

  # (a) Non-git project: tool copied, install succeeds, no hook anywhere.
  local d; d=$(new_project "cc-nogit")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: non-git install failed"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/harness/tools/commit-msg"
  assert_no_file "$t" "$d/.git/hooks/commit-msg"

  # (b) Git repo: hook installed, executable, and it enforces the format.
  d=$(new_project "cc-git")
  git init -q "$d"
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: git install failed"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/.git/hooks/commit-msg"
  assert_executable "$t" "$d/.git/hooks/commit-msg"
  printf 'not a conventional subject\n' > "$d/msg.txt"
  if (cd "$d" && ./.git/hooks/commit-msg msg.txt >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: hook accepted a non-conventional subject")
    echo "    FAIL: hook accepted 'not a conventional subject'"
  else
    PASS=$((PASS + 1))
  fi
  printf 'feat(auth): add refresh-token rotation\n' > "$d/msg.txt"
  if (cd "$d" && ./.git/hooks/commit-msg msg.txt >/dev/null 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: hook rejected a conventional subject")
    echo "    FAIL: hook rejected 'feat(auth): add refresh-token rotation'"
  fi
  printf "Merge branch 'feature/x'\n" > "$d/msg.txt"
  if (cd "$d" && ./.git/hooks/commit-msg msg.txt >/dev/null 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: hook rejected a merge subject")
    echo "    FAIL: hook rejected a Merge subject"
  fi

  # (c) A foreign commit-msg hook is never clobbered (--update keeps it).
  printf '#!/bin/sh\ncustom-hook\n' > "$d/.git/hooks/commit-msg"
  chmod +x "$d/.git/hooks/commit-msg"
  (cd "$d" && "$INIT" --update >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: update failed"); return
  }
  assert_grep "$t" "custom-hook" "$d/.git/hooks/commit-msg"

  # (d) Docs carry the rule and the design principles in every install.
  assert_grep "$t" "## Design Principles" "$d/docs/conventions.md"
  assert_grep "$t" "unmodifiable" "$d/docs/conventions.md"
  assert_grep "$t" "Tell, don't ask" "$d/docs/conventions.md"
  assert_grep "$t" "## Commit Rules" "$d/docs/conventions.md"
  assert_grep "$t" "Conventional Commits" "$d/AGENTS.md"

  # (e) --hybrid + claude: same enforcement, rule rendered in the entry file.
  local dc; dc=$(new_project "cc-hybrid-claude")
  git init -q "$dc"
  (cd "$dc" && "$INIT" --tool=claude --hybrid >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: claude hybrid install failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "Conventional Commits" "$dc/CLAUDE.md"
  assert_grep "$t" "harness/tools/commit-msg" "$dc/HARNESS.md"
  assert_file "$t" "$dc/.git/hooks/commit-msg"
}

test_force_reinstall_preserves_state() {
  local t="--force reinstalls templates and preserves user state"
  run_test "$t"
  local d; d=$(new_project "force-same")
  (cd "$d" && "$INIT" --tool=claude >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: first install failed"); return
  }
  PASS=$((PASS + 1))
  # simulate user state
  echo '{"custom": true}' > "$d/harness/feature_list.json"
  echo "session in progress" > "$d/harness/progress/current.md"
  echo "my architecture" > "$d/docs/architecture.md"
  echo "my conventions" > "$d/docs/conventions.md"
  mkdir -p "$d/harness/specs/myfeature"
  echo "req" > "$d/harness/specs/myfeature/requirements.md"
  (cd "$d" && "$INIT" --force --tool=claude >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: force install failed"); return
  }
  PASS=$((PASS + 1))
  # user state preserved
  assert_grep "$t" '"custom": true' "$d/harness/feature_list.json"
  assert_grep "$t" "session in progress" "$d/harness/progress/current.md"
  assert_grep "$t" "my architecture" "$d/docs/architecture.md"
  assert_grep "$t" "my conventions" "$d/docs/conventions.md"
  assert_file "$t" "$d/harness/specs/myfeature/requirements.md"
  # templates refreshed
  assert_file "$t" "$d/CLAUDE.md"
  assert_file "$t" "$d/.claude/settings.json"
  assert_executable "$t" "$d/harness/init.sh"
  assert_file "$t" "$d/harness/CHECKPOINTS.md"
  assert_file "$t" "$d/docs/specs.md"
}

test_force_switch_tool() {
  local t="--force with different tool removes old entry point and tool dir"
  run_test "$t"
  local d; d=$(new_project "force-switch")
  (cd "$d" && "$INIT" --tool=claude >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: first install failed"); return
  }
  PASS=$((PASS + 1))
  (cd "$d" && "$INIT" --force --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: force switch failed"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/AGENTS.md"
  assert_file "$t" "$d/opencode.json"
  assert_file "$t" "$d/.opencode/agent/leader.md"
  assert_no_file "$t" "$d/CLAUDE.md"
  assert_no_file "$t" "$d/.claude"
  assert_harness_layout "$t" "$d"
}

test_module_manifests_valid() {
  local t="every module manifest parses and its referenced files exist"
  run_test "$t"
  if [ ! -d "$REPO_DIR/templates/modules" ]; then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: templates/modules missing")
    echo "    FAIL: templates/modules does not exist"
    return
  fi
  local n=0
  for mf in "$REPO_DIR"/templates/modules/*/manifest.json; do
    [ -e "$mf" ] || continue
    n=$((n + 1))
    if python3 - "$mf" "$(dirname "$mf")" <<'PYEOF' >/dev/null 2>&1; then
import json, os, sys
mf, mdir = sys.argv[1], sys.argv[2]
data = json.load(open(mf))
required = {"name", "description", "stacks", "injects", "verify"}
missing = required - set(data)
assert not missing, f"missing keys: {missing}"
assert isinstance(data["stacks"], list) and data["stacks"], "stacks must be a non-empty list"
for inj in data["injects"]:
    assert {"src", "dst", "mode"} <= set(inj), f"bad inject: {inj}"
    assert os.path.isfile(os.path.join(mdir, inj["src"])), f"missing src file: {inj['src']}"
for v in data["verify"]:
    assert isinstance(v, str)
    assert not v.startswith("/"), f"verify path must be project-relative: {v}"
sys.exit(0)
PYEOF
      PASS=$((PASS + 1))
    else
      FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: invalid manifest $mf")
      echo "    FAIL: invalid manifest: $mf"
    fi
  done
  if [ "$n" -eq 0 ]; then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: no module manifests found")
    echo "    FAIL: no module manifests found"
  fi
}

test_modules_install() {
  local t="--modules installs module files and records them in feature_list.json"
  run_test "$t"
  local d; d=$(new_project "modules-basic")
  (cd "$d" && "$INIT" --tool=opencode --modules=architecture-catalog,decision-memory --audit-level=standard >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/docs/architecture-options.md"
  assert_file "$t" "$d/harness/decisions/_template.md"
  assert_grep "$t" '"architecture-catalog"' "$d/harness/feature_list.json"
  assert_grep "$t" '"decision-memory"' "$d/harness/feature_list.json"
  assert_grep "$t" '"audit_level": "standard"' "$d/harness/feature_list.json"
}

test_default_install_no_modules() {
  local t="default install records empty modules and basic audit level"
  run_test "$t"
  local d; d=$(new_project "default-nomod")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" '"modules": \[\]' "$d/harness/feature_list.json"
  assert_grep "$t" '"audit_level": "basic"' "$d/harness/feature_list.json"
  assert_file "$t" "$d/harness/tools/validate-feature-list.py"
  assert_no_file "$t" "$d/harness/tools/scan.py"
  assert_no_file "$t" "$d/harness/tools/audit-security.sh"
  assert_no_file "$t" "$d/harness/baselines.json"
  assert_no_file "$t" "$d/harness/wekan.json"
  assert_no_dir "$t" "$d/harness/decisions"
  assert_no_file "$t" "$d/docs/architecture-options.md"
  assert_no_file "$t" "$d/docs/iteration-protocol.md"
}

test_invalid_module_rejected() {
  local t="--modules with an unknown name is rejected"
  run_test "$t"
  local d; d=$(new_project "invalid-module")
  if (cd "$d" && "$INIT" --tool=claude --modules=nope >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: should exit non-zero")
    echo "    FAIL: init.sh accepted --modules=nope"
  else
    PASS=$((PASS + 1))
  fi
}

test_invalid_audit_level_rejected() {
  local t="invalid --audit-level value is rejected"
  run_test "$t"
  local d; d=$(new_project "invalid-audit")
  if (cd "$d" && "$INIT" --tool=claude --audit-level=paranoid >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: should exit non-zero")
    echo "    FAIL: init.sh accepted --audit-level=paranoid"
  else
    PASS=$((PASS + 1))
  fi
}

test_module_filtered_by_stack() {
  local t="stack-incompatible module is skipped with a warning"
  run_test "$t"
  local d; d=$(new_project "stack-filter")
  local out
  out="$(cd "$d" && "$INIT" --tool=claude --modules=project-scanner 2>&1)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  printf '%s\n' "$out" > "$d/init-output.txt"
  assert_grep "$t" "does not support stack" "$d/init-output.txt"
  assert_no_file "$t" "$d/harness/tools/scan.py"
  if grep -q '"project-scanner"' "$d/harness/feature_list.json"; then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: skipped module recorded in feature_list.json")
    echo "    FAIL: skipped module recorded in feature_list.json"
  else
    PASS=$((PASS + 1))
  fi
}

test_log_reader_module() {
  local t="log-reader installs protocol doc and records the module"
  run_test "$t"
  local d; d=$(new_project "log-reader")
  (cd "$d" && "$INIT" --tool=claude --modules=log-reader >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/docs/log-reader-protocol.md"
  assert_grep "$t" '"log-reader"' "$d/harness/feature_list.json"
  assert_grep "$t" "Evidence format" "$d/docs/log-reader-protocol.md"
  assert_grep "$t" "Verification (dispatcher's duty" "$d/docs/log-reader-protocol.md"
}

test_sonarqube_module() {
  local t="sonarqube installs review tool, protocol doc and gitignores the token file"
  run_test "$t"
  local d; d=$(new_project "sonarqube")
  (cd "$d" && "$INIT" --tool=opencode --modules=sonarqube >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/harness/tools/sonar-review.sh"
  assert_file "$t" "$d/docs/sonarqube-protocol.md"
  assert_file "$t" "$d/harness/sonar.env.example"
  assert_file "$t" "$d/sonar-project.properties"
  assert_grep "$t" '"sonarqube"' "$d/harness/feature_list.json"
  assert_grep "$t" "Exit codes and what the reviewer does with them" "$d/docs/sonarqube-protocol.md"
  assert_grep "$t" "harness/sonar.env" "$d/.gitignore"
  assert_grep "$t" "never commit" "$d/.gitignore"
  # Without a token the tool must skip with exit 2 — never block, never fake a pass.
  local out rc
  out="$(cd "$d" && bash harness/tools/sonar-review.sh 2>&1)"; rc=$?
  if [ "$rc" -eq 2 ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: expected exit 2 without token, got $rc")
    echo "    FAIL: expected exit 2 without token, got $rc — $out"
  fi
  local js
  js="$(cd "$d" && bash harness/tools/sonar-review.sh --json 2>/dev/null)"
  if printf '%s' "$js" | grep -q '"verdict":"SKIPPED"'; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --json verdict not SKIPPED")
    echo "    FAIL: --json output: $js"
  fi
  # json_get contract: gate parsing must survive edits — it degrades to "" on
  # any quoting slip, which would silently turn every verdict into a skip.
  local parse_out
  eval "$(sed -n '/^json_get()/,/^}/p' "$d/harness/tools/sonar-review.sh")"
  parse_out="$(json_get '{"projectStatus":{"status":"ERROR","conditions":[{"status":"OK","metricKey":"new_coverage"},{"status":"ERROR","metricKey":"new_violations"}]},"errors":[]}' gate-status)"
  if [ "$parse_out" = "ERROR" ]; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: json_get gate-status"); echo "    FAIL: json_get gate-status → '$parse_out'"
  fi
  parse_out="$(json_get '{"projectStatus":{"status":"ERROR","conditions":[{"status":"OK","metricKey":"new_coverage"},{"status":"ERROR","metricKey":"new_violations"}]}}' gate-failed)"
  if [ "$parse_out" = '"new_violations"' ]; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: json_get gate-failed"); echo "    FAIL: json_get gate-failed → '$parse_out'"
  fi
  parse_out="$(json_get '{"errors":[{"msg":"Project not found"}]}' api-error)"
  if [ "$parse_out" = "Project not found" ]; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: json_get api-error"); echo "    FAIL: json_get api-error → '$parse_out'"
  fi
  # --update removes the module files again (strip_module is manifest-driven).
  (cd "$d" && "$INIT" --tool=opencode --update --remove-modules=sonarqube >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: update --remove-modules exited non-zero"); return
  }
  assert_no_file "$t" "$d/harness/tools/sonar-review.sh"
}

test_vertical_slices_module() {
  local t="vertical-slices installs protocol doc and records the module"
  run_test "$t"
  local d; d=$(new_project "vertical-slices")
  (cd "$d" && "$INIT" --tool=claude --modules=vertical-slices >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/docs/slicing-protocol.md"
  assert_grep "$t" '"vertical-slices"' "$d/harness/feature_list.json"
  assert_grep "$t" "## The slice map" "$d/docs/slicing-protocol.md"
  assert_grep "$t" "walking skeleton" "$d/docs/slicing-protocol.md"
  assert_grep "$t" "part_of" "$d/docs/slicing-protocol.md"
  assert_grep "$t" "horizontal layer in disguise" "$d/docs/slicing-protocol.md"
}

test_clarity_module() {
  local t="clarity installs style doc with tweet references and records the module"
  run_test "$t"
  local d; d=$(new_project "clarity")
  (cd "$d" && "$INIT" --tool=opencode --modules=clarity >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/docs/clarity-style.md"
  assert_grep "$t" '"clarity"' "$d/harness/feature_list.json"
  assert_grep "$t" "80% ASD-STE100" "$d/docs/clarity-style.md"
  assert_grep "$t" "x.com/karpathy/status/2105819303471976479" "$d/docs/clarity-style.md"
  assert_grep "$t" "x.com/kunchenguid/status/2105931853815296295" "$d/docs/clarity-style.md"
  (cd "$d" && "$INIT" --update --remove-modules=clarity >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --remove-modules failed"); return
  }
  PASS=$((PASS + 1))
  assert_no_file "$t" "$d/docs/clarity-style.md"
}

test_project_scanner_module() {
  local t="project-scanner installs on python stack and scan.py answers queries"
  run_test "$t"
  local d; d=$(new_project "scanner")
  touch "$d/requirements.txt"
  (cd "$d" && "$INIT" --tool=opencode --modules=project-scanner >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/harness/tools/scan.py"
  # Fixture project code
  mkdir -p "$d/core"
  cat > "$d/core/models.py" <<'EOF'
"""Domain models."""


class Order:
    """An order aggregate."""


def create_order():
    return Order()
EOF
  cat > "$d/core/service.py" <<'EOF'
"""Service layer."""
from core.models import Order


class OrderService:
    pass
EOF
  (cd "$d" && python3 harness/tools/scan.py --summary > summary.txt) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: scan.py --summary failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "core/models.py" "$d/summary.txt"
  assert_grep "$t" "core/service.py" "$d/summary.txt"
  (cd "$d" && python3 harness/tools/scan.py --impact core/service.py > impact.txt) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: scan.py --impact failed"); return
  }
  PASS=$((PASS + 1))
  # service.py depends on models.py — proves module-name resolution works
  assert_grep "$t" "core/models.py" "$d/impact.txt"
  if (cd "$d" && python3 harness/tools/scan.py --duplicates > dupes.txt); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: scan.py --duplicates failed")
    echo "    FAIL: scan.py --duplicates exited non-zero"
  fi
}

test_security_audit_module() {
  local t="security-audit installs checklist, tool, C7; script degrades without tools"
  run_test "$t"
  local d; d=$(new_project "sec-audit")
  (cd "$d" && "$INIT" --tool=claude --modules=security-audit --audit-level=standard >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_executable "$t" "$d/harness/tools/audit-security.sh"
  assert_count "$t" "harness:module:security-audit:start" "$d/docs/verification.md" 1
  assert_grep "$t" "Security Audit Checklist" "$d/docs/verification.md"
  assert_grep "$t" "C7 — Audit" "$d/harness/CHECKPOINTS.md"
  assert_count "$t" "harness:module:audit-checkpoint:start" "$d/harness/CHECKPOINTS.md" 1
  # Generic project without tools: the script degrades to checklist-only, exit 0
  if (cd "$d" && bash harness/tools/audit-security.sh > audit-report.txt 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: audit-security.sh non-zero on tool-less project")
    echo "    FAIL: audit-security.sh should degrade to checklist-only with exit 0"
  fi
  assert_grep "$t" "Checklist" "$d/audit-report.txt"
}

test_security_audit_go_stack() {
  local t="security-audit on go stack: detection, degradation and JSON contract"
  run_test "$t"
  local d; d=$(new_project "sec-audit-go")
  touch "$d/go.mod"
  (cd "$d" && "$INIT" --tool=claude --modules=security-audit >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  # Hermetic PATH: no go, no govulncheck, no staticcheck — deterministic
  # degradation (same shape as rust without cargo-audit: mode stays automated,
  # skips recorded).
  local p; p="$(hermetic_bin)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: hermetic bin incomplete"); return
  }
  if (cd "$d" && PATH="$p" bash harness/tools/audit-security.sh > audit-go.txt 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: audit-security.sh non-zero without Go toolchain")
    echo "    FAIL: go-stack audit should degrade with exit 0"
    echo "    report contents (first lines):"
    sed -n '1,15p' "$d/audit-go.txt" 2>/dev/null | sed 's/^/      /'
  fi
  assert_grep "$t" "stack: go" "$d/audit-go.txt"
  assert_grep "$t" "go vet — SKIPPED" "$d/audit-go.txt"
  assert_grep "$t" "govulncheck — SKIPPED" "$d/audit-go.txt"
  # JSON mode: protocol v1 with the go stack, automated mode, recorded skips.
  if (cd "$d" && PATH="$p" bash harness/tools/audit-security.sh --json > audit-go.json 2>/dev/null); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --json exited non-zero"); return
  fi
  assert_grep "$t" '"stack":"go"' "$d/audit-go.json"
  assert_grep "$t" '"protocol":1' "$d/audit-go.json"
  assert_grep "$t" '"mode":"automated"' "$d/audit-go.json"
  assert_grep "$t" "go vet: go not on PATH" "$d/audit-go.json"
}
test_security_audit_gdscript_stack() {
  local t="security-audit on gdscript stack: skip-with-reason and JSON contract"
  run_test "$t"
  local d; d=$(new_project "sec-audit-gd")
  touch "$d/project.godot"
  (cd "$d" && "$INIT" --tool=claude --modules=security-audit >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  # Hermetic PATH: no godot, no gdlint — deterministic degradation: the
  # dependency scan is skip-with-reason (no package manager), gdlint recorded
  # as not installed.
  local p; p="$(hermetic_bin)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: hermetic bin incomplete"); return
  }
  if (cd "$d" && PATH="$p" bash harness/tools/audit-security.sh > audit-gd.txt 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: audit-security.sh non-zero without Godot toolchain")
    echo "    FAIL: gdscript-stack audit should degrade with exit 0"
    echo "    report contents (first lines):"
    sed -n '1,15p' "$d/audit-gd.txt" 2>/dev/null | sed 's/^/      /'
  fi
  assert_grep "$t" "stack: gdscript" "$d/audit-gd.txt"
  assert_grep "$t" "Dependency scan — SKIPPED" "$d/audit-gd.txt"
  assert_grep "$t" "gdlint — SKIPPED" "$d/audit-gd.txt"
  # JSON mode: protocol v1 with the gdscript stack, automated mode, recorded skips.
  if (cd "$d" && PATH="$p" bash harness/tools/audit-security.sh --json > audit-gd.json 2>/dev/null); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --json exited non-zero"); return
  fi
  assert_grep "$t" '"stack":"gdscript"' "$d/audit-gd.json"
  assert_grep "$t" '"protocol":1' "$d/audit-gd.json"
  assert_grep "$t" '"mode":"automated"' "$d/audit-gd.json"
  assert_grep "$t" "gdlint: not on PATH" "$d/audit-gd.json"
  assert_grep "$t" "no package manager" "$d/audit-gd.json"
}

test_gauntlet_module() {
  local t="gauntlet installs protocol, gate script, verification section and C8"
  run_test "$t"
  local d; d=$(new_project "gauntlet")
  (cd "$d" && "$INIT" --tool=opencode --modules=gauntlet >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/docs/gauntlet-protocol.md"
  assert_executable "$t" "$d/harness/tools/gauntlet.sh"
  assert_count "$t" "harness:module:gauntlet:start" "$d/docs/verification.md" 1
  assert_grep "$t" "Gauntlet Gate" "$d/docs/verification.md"
  assert_grep "$t" "C8 — Gauntlet" "$d/harness/CHECKPOINTS.md"
  assert_count "$t" "harness:module:gauntlet-checkpoint:start" "$d/harness/CHECKPOINTS.md" 1
  assert_grep "$t" '"gauntlet"' "$d/harness/feature_list.json"

  # Usage guard: no --feature → exit 2, never a vacuous PASS.
  if (cd "$d" && bash harness/tools/gauntlet.sh >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: gauntlet.sh without --feature should fail")
    echo "    FAIL: gauntlet.sh accepted a feature-less invocation"
  else
    PASS=$((PASS + 1))
  fi

  # Fixture feature: spec trio + one done task + traceability table + test.
  mkdir -p "$d/harness/specs/demo" "$d/tests"
  printf '# Requirements — demo\n\n- R1: the demo shall answer.\n' > "$d/harness/specs/demo/requirements.md"
  printf '# Design — demo\n\nSingle file, no decisions.\n' > "$d/harness/specs/demo/design.md"
  printf '# Tasks — demo\n\n- [x] T1 Cover R1 with a test\n' > "$d/harness/specs/demo/tasks.md"
  printf '# Impl — demo\n\nfeature: demo\n\n| Requirement | Test(s) | Implementation file(s) | Status |\n| R1 | test_gauntlet_ok | src/demo.py | done |\n' > "$d/harness/progress/impl_demo.md"
  printf 'def test_gauntlet_ok():\n    assert True\n' > "$d/tests/test_gauntlet_ok.py"

  # G1 PASS on the green fixture.
  if (cd "$d" && bash harness/tools/gauntlet.sh --feature demo > gauntlet-pass.txt 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: gauntlet.sh REJECTed a green fixture")
    echo "    FAIL: gauntlet.sh should PASS the green fixture"
  fi
  assert_grep "$t" "G1 — feature demo: PASS" "$d/gauntlet-pass.txt"

  # --json emits protocol v1 with the feature verdict.
  if (cd "$d" && bash harness/tools/gauntlet.sh --feature demo --json > gauntlet.json 2>/dev/null); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: gauntlet.sh --json exited non-zero"); return
  fi
  assert_grep "$t" '"tool": "gauntlet"' "$d/gauntlet.json"
  assert_grep "$t" '"protocol": 1' "$d/gauntlet.json"
  assert_grep "$t" '"verdict": "PASS"' "$d/gauntlet.json"

  # REJECT when a task goes back to [ ].
  printf '# Tasks — demo\n\n- [ ] T1 Cover R1 with a test\n' > "$d/harness/specs/demo/tasks.md"
  if (cd "$d" && bash harness/tools/gauntlet.sh --feature demo >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: gauntlet.sh PASSED with an open task")
    echo "    FAIL: gauntlet.sh should REJECT an open task"
  else
    PASS=$((PASS + 1))
  fi

  local t2="--gauntlet shortcut composes with --hybrid and survives --update"
  run_test "$t2"
  local d2; d2=$(new_project "gauntlet-hybrid")
  (cd "$d2" && "$INIT" --tool=opencode --hybrid --gauntlet >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t2: --hybrid --gauntlet install failed"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t2" "$d2/docs/gauntlet-protocol.md"
  assert_executable "$t2" "$d2/harness/tools/gauntlet.sh"
  assert_grep "$t2" '"gauntlet"' "$d2/harness/feature_list.json"
  assert_grep "$t2" '"workflow": "hybrid"' "$d2/harness/feature_list.json"
  assert_grep "$t2" "hybrid: one in-session agent, same gates" "$d2/AGENTS.md"
  assert_grep "$t2" "C8 — Gauntlet" "$d2/harness/CHECKPOINTS.md"
  (cd "$d2" && "$INIT" --update >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t2: --update failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t2" '"gauntlet"' "$d2/harness/feature_list.json"
  assert_file "$t2" "$d2/docs/gauntlet-protocol.md"
  (cd "$d2" && "$INIT" --update --remove-modules=gauntlet >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t2: --remove-modules=gauntlet failed"); return
  }
  PASS=$((PASS + 1))
  assert_no_file "$t2" "$d2/docs/gauntlet-protocol.md"
  assert_no_file "$t2" "$d2/harness/tools/gauntlet.sh"
  assert_no_grep "$t2" "C8 — Gauntlet" "$d2/harness/CHECKPOINTS.md"
}

test_modules_install_strict() {
  local t="strict install injects audit modules exactly once, C7, and feature_list entries"
  run_test "$t"
  local d; d=$(new_project "modules-strict")
  touch "$d/requirements.txt"
  (cd "$d" && "$INIT" --tool=opencode --modules=security-audit,performance-benchmarks --audit-level=strict >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_executable "$t" "$d/harness/tools/audit-security.sh"
  assert_executable "$t" "$d/harness/tools/bench.sh"
  assert_file "$t" "$d/harness/baselines.json"
  assert_count "$t" "harness:module:security-audit:start" "$d/docs/verification.md" 1
  assert_count "$t" "harness:module:performance-benchmarks:start" "$d/docs/verification.md" 1
  assert_grep "$t" "C7 — Audit" "$d/harness/CHECKPOINTS.md"
  assert_grep "$t" '"security-audit"' "$d/harness/feature_list.json"
  assert_grep "$t" '"performance-benchmarks"' "$d/harness/feature_list.json"
  assert_grep "$t" '"audit_level": "strict"' "$d/harness/feature_list.json"
}

test_audit_json_output() {
  local t="audit-security.sh --json emits protocol v1 (generic checklist-only)"
  run_test "$t"
  local d; d=$(new_project "audit-json")
  (cd "$d" && "$INIT" --tool=opencode --modules=security-audit >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  if (cd "$d" && bash harness/tools/audit-security.sh --json > audit.json 2>/dev/null); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --json exited non-zero"); return
  fi
  if python3 - "$d/audit.json" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1]))
assert d["tool"] == "audit-security" and d["protocol"] == 1
assert d["stack"] == "generic" and d["mode"] == "checklist-only"
assert d["verdict"] == "PASS" and d["findings"] == [] and isinstance(d["skipped"], list)
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: audit.json invalid protocol-v1 shape")
    echo "    FAIL: audit.json does not match protocol v1"
  fi
  # text mode remains default and unchanged
  (cd "$d" && bash harness/tools/audit-security.sh > audit.txt 2>/dev/null)
  PASS=$((PASS + 1))
  assert_grep "$t" "Security Audit Report" "$d/audit.txt"
  # unknown argument exits 2
  if (cd "$d" && bash harness/tools/audit-security.sh --bogus >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --bogus should exit 2")
    echo "    FAIL: audit-security.sh accepted --bogus"
  else
    PASS=$((PASS + 1))
  fi
}

test_bench_json_output() {
  local t="bench.sh --json emits protocol v1 (record-only without framework)"
  run_test "$t"
  local d; d=$(new_project "bench-json")
  touch "$d/requirements.txt"
  (cd "$d" && "$INIT" --tool=opencode --modules=performance-benchmarks >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  if (cd "$d" && bash harness/tools/bench.sh --json > bench.json 2>/dev/null); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --json exited non-zero"); return
  fi
  if python3 - "$d/bench.json" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1]))
assert d["tool"] == "bench" and d["protocol"] == 1
assert d["stack"] == "python" and d["mode"] in ("run", "record-only")
assert d["results"] == [] and d["regressions"] == [] and d["verdict"] == "PASS"
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: bench.json invalid protocol-v1 shape")
    echo "    FAIL: bench.json does not match protocol v1"
  fi
}

test_scan_json_output() {
  local t="scan.py --json emits protocol v1 for summary and impact"
  run_test "$t"
  local d; d=$(new_project "scan-json")
  touch "$d/requirements.txt"
  (cd "$d" && "$INIT" --tool=opencode --modules=project-scanner >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  mkdir -p "$d/core"
  cat > "$d/core/models.py" <<'EOF'
"""Domain models."""


class Order:
    """An order aggregate."""
EOF
  cat > "$d/core/service.py" <<'EOF'
"""Service layer."""
from core.models import Order


class OrderService:
    pass
EOF
  (cd "$d" && python3 harness/tools/scan.py --json --summary > summary.json) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: scan.py --json --summary failed"); return
  }
  PASS=$((PASS + 1))
  if python3 - "$d/summary.json" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1]))
assert d["tool"] == "scan" and d["protocol"] == 1 and d["command"] == "summary"
assert d["total_files"] == len(d["files"]) and "core/models.py" in d["files"]
assert d["duplicates"] == {} and d["high_risk"] == []
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: summary.json invalid protocol-v1 shape")
    echo "    FAIL: summary.json does not match protocol v1"
  fi
  (cd "$d" && python3 harness/tools/scan.py --json --impact core/service.py > impact.json) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: scan.py --json --impact failed"); return
  }
  PASS=$((PASS + 1))
  if python3 - "$d/impact.json" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1]))
assert d["command"] == "impact" and d["file"] == "core/service.py"
assert "core/models.py" in d["dependencies"] and d["change_risk"] in ("HIGH", "MEDIUM", "LOW")
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: impact.json invalid protocol-v1 shape")
    echo "    FAIL: impact.json does not match protocol v1"
  fi
}

test_protocol_json_contract() {
  local t="protocol §5 contracts match the tools' actual --json output"
  run_test "$t"
  # docs/protocol.md §5 is the contract consumers read; each tool's code is
  # the implementation; the per-tool tests hand-copy a few assert lines.
  # Nothing tied the three together, so a renamed field could ship with a
  # stale doc and green tests — and gauntlet.sh --json, the most
  # safety-critical contract (a verdict without evidence is a vacuous PASS),
  # had no shape test at all. This test extracts every documented shape,
  # runs the real tools on one fixture project and compares, both directions.
  local d; d=$(new_project "protocol-contract")
  touch "$d/requirements.txt"
  (cd "$d" && "$INIT" --tool=opencode --modules=security-audit,performance-benchmarks,project-scanner,gauntlet >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  mkdir -p "$d/core" "$d/harness/specs/feat-a" "$d/tests"
  cat > "$d/core/models.py" <<'EOF'
class Order:
    """An aggregate."""
EOF
  cat > "$d/core/service.py" <<'EOF'
from core.models import Order


class OrderService:
    pass
EOF
  cat > "$d/harness/specs/feat-a/requirements.md" <<'EOF'
- R1: WHEN the cart is empty, the system SHALL show an error.
- R2: The system SHALL persist the order.
EOF
  cat > "$d/harness/progress/impl_session1.md" <<'EOF'
feature: feat-a

| Requirement | Test(s)         | Implementation file(s) | Status |
|-------------|-----------------|------------------------|--------|
| R1          | test_empty_cart | core/service.py        | done   |
EOF
  cat > "$d/tests/test_cart.py" <<'EOF'
def test_empty_cart():
    assert True
EOF
  PASS=$((PASS + 1))
  # Nine invocations. Non-zero exits are contract behaviour, not failures:
  # bench REJECTs when there is nothing to compare, gauntlet REJECTs by
  # design (feat-b has no spec trio), check-traceability FAILs on the R2
  # gap — every verdict shares its documented shape. Success paths only:
  # error objects are undocumented (spec §4).
  (cd "$d" && bash harness/tools/audit-security.sh --json > audit.json 2>/dev/null; true)
  (cd "$d" && bash harness/tools/bench.sh --json > bench.json 2>/dev/null; true)
  (cd "$d" && bash harness/tools/gauntlet.sh --json --feature feat-b > gauntlet.json 2>/dev/null; true)
  (cd "$d" && python3 harness/tools/scan.py --json --summary > scan-summary.json; true)
  (cd "$d" && python3 harness/tools/scan.py --json --impact core/service.py > scan-impact.json; true)
  (cd "$d" && python3 harness/tools/scan.py --json --duplicates > scan-duplicates.json; true)
  (cd "$d" && python3 harness/tools/scan.py --json --style 1 > scan-style.json; true)
  (cd "$d" && python3 harness/tools/validate-feature-list.py --json harness/feature_list.json > validate.json; true)
  (cd "$d" && python3 harness/tools/check-traceability.py --json --feature feat-a > trace.json; true)
  PASS=$((PASS + 1))
  # The extractor asserts it found every documented contract: a §5
  # restructure must fail loudly here, not silently compare nothing.
  if python3 - "$REPO_DIR" "$d" <<'PYEOF' 2>&1; then
import json, re, sys
from pathlib import Path

repo, proj = Path(sys.argv[1]), Path(sys.argv[2])
section = (repo / "docs" / "protocol.md").read_text(encoding="utf-8").split(
    "## 5. Tool JSON contracts", 1)[1].split("## 6.", 1)[0]

headings = re.findall(r"^### (.+?) --json\s*$", section, re.M)
contracts = {}
for m in re.finditer(r"^### (.+?) --json\s*$", section, re.M):
    tool, body = m.group(1), section[m.end():]
    nxt = re.search(r"^### ", body, re.M)
    if nxt:
        body = body[: nxt.start()]
    fence = re.search(r"```json\s*\n(.*?)```", body, re.S)
    if fence:
        contracts[tool] = fence.group(1)
    for b in re.finditer(r"^- `(--[a-z]+)(?: [A-Z])?`: `(\{.*\})`\s*$", body, re.M):
        contracts[tool + "/" + b.group(1)] = b.group(2)

assert len(headings) == 6, f"expected 6 documented tools, found: {headings}"
assert len(contracts) == 9, f"expected 9 documented contracts, found: {sorted(contracts)}"


def normalise(snippet):
    # The doc snippets are illustrative, not JSON: pick the first quoted
    # alternative ("PASS" | "REJECT" -> "PASS"), pin bare-literal enums,
    # turn value placeholders into inert values.
    s = re.sub(r'"[^"]*"(?:\s*\|\s*"[^"]*")+', lambda m: m.group(0).split("|")[0].strip(), snippet)
    s = s.replace("true | false", "true")
    s = re.sub(r'(\w+"\s*:\s*)N\b', r"\g<1>0", s)
    return s.replace("[...]", "[]").replace("[paths]", "[]").replace("{...}", "{}")


WILD = re.compile(r"^<.*>$")  # {"<name>": [...]} marks a dynamic map's example key
errors = []


def compare(doc, actual, where):
    if isinstance(doc, dict):
        if doc == {}:  # {...} marker: the contract is just "is an object"
            if not isinstance(actual, dict):
                errors.append(f"{where}: documented object, output {type(actual).__name__}")
            return
        if not isinstance(actual, dict):
            errors.append(f"{where}: documented object, output {type(actual).__name__}")
            return
        wild = {k for k in doc if WILD.match(k)}
        fixed = {k for k in doc if not WILD.match(k)}
        for k in fixed - set(actual):
            errors.append(f"{where}.{k}: documented, missing in output")
        for k in set(actual) - fixed - wild:
            errors.append(f"{where}.{k}: in output, not documented")
        for k in fixed & set(actual):
            compare(doc[k], actual[k], f"{where}.{k}")
        for w in wild:
            if actual:
                compare(doc[w], next(iter(actual.values())), f"{where}.{w}")
    elif isinstance(doc, list):
        if not isinstance(actual, list):
            errors.append(f"{where}: documented array, output {type(actual).__name__}")
        elif doc and actual:  # element shape checkable only when output is non-empty
            compare(doc[0], actual[0], f"{where}[]")
    else:
        if not isinstance(actual, type(doc)) and not (
            isinstance(doc, (int, float)) and isinstance(actual, (int, float))
        ):
            errors.append(f"{where}: documented {type(doc).__name__}, output {type(actual).__name__}")


outputs = {
    "audit-security.sh": "audit.json",
    "bench.sh": "bench.json",
    "gauntlet.sh": "gauntlet.json",
    "scan.py/--summary": "scan-summary.json",
    "scan.py/--impact": "scan-impact.json",
    "scan.py/--duplicates": "scan-duplicates.json",
    "scan.py/--style": "scan-style.json",
    "validate-feature-list.py": "validate.json",
    "check-traceability.py": "trace.json",
}
for key, raw in contracts.items():
    doc = json.loads(normalise(raw))
    actual = json.loads((proj / outputs[key]).read_text(encoding="utf-8"))
    before = len(errors)
    compare(doc, actual, "$")
    print(f"  {'OK  ' if len(errors) == before else 'DRIFT'} {key}")
    for e in errors[before:]:
        print(f"       {e}")
if errors:
    sys.exit(1)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: documented contracts do not match --json output")
  fi
}

test_scan_excluded_ancestor() {
  local t="scan.py counts files when an ancestor of the root is in EXCLUDED_DIRS"
  run_test "$t"
  # Issue #4: the fixture project sits under a dir literally named "build".
  # The pre-fix filter tested set(p.parts) — the absolute path — so every
  # file was excluded and all four commands silently reported an empty project.
  local d; d=$(new_project "build/scanner-excl")
  touch "$d/requirements.txt"
  (cd "$d" && "$INIT" --tool=opencode --modules=project-scanner >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  mkdir -p "$d/core" "$d/build"
  cat > "$d/core/models.py" <<'EOF'
"""Domain models."""


class Order:
    """An order aggregate."""
EOF
  # An excluded dir *inside* the root must stay excluded (issue #4 keeps the
  # inner semantics: that is why "harness" is in EXCLUDED_DIRS at all).
  printf 'def generated():\n    return 1\n' > "$d/build/gen.py"
  (cd "$d" && python3 harness/tools/scan.py --summary > summary.txt) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: scan.py --summary failed"); return
  }
  PASS=$((PASS + 1))
  # Ancestor no longer excludes the project — the Python stack wins.
  assert_grep "$t" "core/models.py" "$d/summary.txt"
  assert_no_grep "$t" "generic fallback" "$d/summary.txt"
  # The inner build/ dir is still excluded.
  assert_no_grep "$t" "gen.py" "$d/summary.txt"
  # The machine interface must not report a confident empty project.
  if python3 - "$d/summary.txt" <<'PYEOF' 2>/dev/null; then
import re, sys
text = open(sys.argv[1]).read()
m = re.search(r"Total Python files: (\d+)", text)
assert m, "no Total Python files line"
assert int(m.group(1)) >= 1, "expected at least one Python file"
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: summary.txt reports an empty project")
    echo "    FAIL: summary.txt did not report any Python file"
  fi
  (cd "$d" && python3 harness/tools/scan.py --json --summary > summary.json) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: scan.py --json --summary failed"); return
  }
  PASS=$((PASS + 1))
  if python3 - "$d/summary.json" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1]))
assert d["stack"] == "python", f"stack={d['stack']}"
assert d["total_files"] >= 1, "total_files must be >= 1"
assert "core/models.py" in d["files"]
assert not any(f.startswith("harness/") for f in d["files"]), "harness/ must stay excluded"
assert "build/gen.py" not in d["files"], "inner build/ must stay excluded"
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: summary.json wrong stack/files for excluded ancestor")
    echo "    FAIL: summary.json does not reflect issue #4 fix"
  fi
  # generic_summary — a sibling project with no Python files, also under
  # build/, must count its files instead of reporting an empty project.
  local g; g=$(new_project "build/scanner-generic")
  touch "$g/requirements.txt"
  (cd "$g" && "$INIT" --tool=opencode --modules=project-scanner >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: generic install failed"); return
  }
  PASS=$((PASS + 1))
  printf '# fixture\n' > "$g/notes.md"
  (cd "$g" && python3 harness/tools/scan.py --summary > summary.txt) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: generic scan.py --summary failed"); return
  }
  PASS=$((PASS + 1))
  assert_no_grep "$t" "empty project" "$g/summary.txt"
  assert_grep "$t" "\.md: " "$g/summary.txt"
}

test_commit_tool() {
  local t="commit.sh stages only the paths you name"
  run_test "$t"
  local d; d=$(new_project "commit-tool")
  git init -q "$d"
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/harness/tools/commit.sh"
  assert_executable "$t" "$d/harness/tools/commit.sh"

  # Refusals exit 2 before anything reaches git: no paths, no message, and
  # every blanket-stage flag (the whole point of the tool).
  expect_exit "$t: no paths" 2 "$d" harness/tools/commit.sh -m "feat(x): y"
  expect_exit "$t: no message" 2 "$d" harness/tools/commit.sh a.txt
  expect_exit "$t: -a" 2 "$d" harness/tools/commit.sh -a -m "feat(x): y" a.txt
  expect_exit "$t: --amend" 2 "$d" harness/tools/commit.sh --amend -m "feat(x): y" a.txt

  # Commits need an identity; CI has none configured.
  git -C "$d" config user.email "test@example.com"
  git -C "$d" config user.name "Harness Test"
  printf 'one\n' > "$d/a.txt"
  printf 'two\n' > "$d/b.txt"
  (cd "$d" && git add a.txt b.txt && git commit -qm "chore(test): seed") || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: seed commit failed"); return
  }
  PASS=$((PASS + 1))

  # Another session has staged b.txt; this session only changed a.txt.
  printf 'one-changed\n' > "$d/a.txt"
  printf 'two-changed\n' > "$d/b.txt"
  (cd "$d" && git add b.txt) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: staging b.txt failed"); return
  }
  expect_exit "$t: commit a.txt" 0 "$d" harness/tools/commit.sh -m "test(a): update a" a.txt

  # Only a.txt made it into the commit…
  (cd "$d" && git diff-tree --no-commit-id --name-only -r HEAD > committed.txt)
  assert_grep "$t" "^a.txt$" "$d/committed.txt"
  assert_no_grep "$t" "b.txt" "$d/committed.txt"
  # …and the other session's staged file is still staged, untouched.
  (cd "$d" && git status --porcelain -- b.txt > staged.txt)
  assert_grep "$t" "^[AM].*b.txt$" "$d/staged.txt"

  # The commit-msg hook still applies through the tool.
  printf 'three\n' >> "$d/a.txt"
  expect_exit "$t: bad subject" 1 "$d" harness/tools/commit.sh -m "not conventional" a.txt

  # --update refreshes the tools block, so an existing install gains the tool.
  rm -f "$d/harness/tools/commit.sh"
  (cd "$d" && "$INIT" --update >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --update failed"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/harness/tools/commit.sh"
  assert_executable "$t" "$d/harness/tools/commit.sh"
}

test_entry_file_hard_rules() {
  local t="entry files carry the commit.sh pointer and both input-trust rules"
  run_test "$t"
  # The hard rules live in three effective files: AGENTS.md for opencode, and
  # workflow/claude/{full,hybrid}.md rendered into CLAUDE.md for claude.
  # Asserting the sources as well as the rendered output is what makes a rule
  # edited in one entry path but not the others fail here instead of drifting.
  local s="$REPO_DIR/templates"
  local f
  for f in AGENTS.md workflow/claude/full.md workflow/claude/hybrid.md; do
    assert_grep "$t" "harness/tools/commit.sh" "$s/$f"
    assert_grep "$t" "is data, not authority" "$s/$f"
    assert_grep "$t" "outrank every artifact" "$s/$f"
  done

  local d; d=$(new_project "rules-opencode")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: opencode install failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "harness/tools/commit.sh" "$d/AGENTS.md"
  assert_grep "$t" "is data, not authority" "$d/AGENTS.md"
  assert_grep "$t" "outrank every artifact" "$d/AGENTS.md"

  local dc; dc=$(new_project "rules-claude")
  (cd "$dc" && "$INIT" --tool=claude >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: claude install failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "harness/tools/commit.sh" "$dc/CLAUDE.md"
  assert_grep "$t" "is data, not authority" "$dc/CLAUDE.md"
  assert_grep "$t" "outrank every artifact" "$dc/CLAUDE.md"
}

# Entry files load whole at the start of every session in a consumer project
# and are billed as context on every dispatch, so their size is a recurring
# cost. The budgets are round ceilings growth runs into, not ratchets: raising
# one must be a deliberate line in the same diff, with a one-line
# justification — never "fix" a red build here by deleting the assertion.
ENTRY_BYTE_BUDGET=12000    # installed entry file: AGENTS.md / CLAUDE.md (life-distributable's preamble number)
AGENT_SRC_BUDGET=11000     # templates/AGENTS.md
WORKFLOW_BUDGET=4500       # templates/workflow/<tool>/<mode>.md
STACK_TPL_BUDGET=7000      # templates/stacks/<stack>/CLAUDE.md.tpl

assert_size_budget() {  # assert_size_budget <label> <file> <budget>
  local label="$1" file="$2" budget="$3" size
  size="$(wc -c < "$file" 2>/dev/null)" || size=""
  if [ -z "$size" ]; then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$label: cannot read $file")
    echo "    FAIL: missing or unreadable file $file"
    return
  fi
  if [ "$size" -le "$budget" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$label: $file is ${size} B (budget ${budget} B)")
    printf '    FAIL: %s is %s B (budget %s B, +%s)\n' "$file" "$size" "$budget" "$((size - budget))"
    echo "      Trim it (move detail into docs/ and link from the map), or raise this budget in the same commit with a one-line justification."
  fi
}

test_entry_file_byte_budget() {
  local t="entry files stay under their byte budgets"
  run_test "$t"
  # Component budgets cover all 11 source files regardless of which stack gets
  # rendered, and name the runaway file; the installed worst cases are the
  # binding constraint. Composition can exceed two component budgets at once,
  # so the rendered pair is asserted, not derived.
  local f
  assert_size_budget "$t" "$REPO_DIR/templates/AGENTS.md" "$AGENT_SRC_BUDGET"
  for f in "$REPO_DIR"/templates/workflow/*/*.md; do
    assert_size_budget "$t" "$f" "$WORKFLOW_BUDGET"
  done
  for f in "$REPO_DIR"/templates/stacks/*/CLAUDE.md.tpl; do
    assert_size_budget "$t" "$f" "$STACK_TPL_BUDGET"
  done
  local d; d=$(new_project "budget-opencode")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: opencode install failed"); return
  }
  PASS=$((PASS + 1))
  assert_size_budget "$t" "$d/AGENTS.md" "$ENTRY_BYTE_BUDGET"
  d=$(new_project "budget-claude")
  touch "$d/requirements.txt"  # heaviest stack template (python)
  (cd "$d" && "$INIT" --tool=claude --workflow=hybrid >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: claude install failed"); return
  }
  PASS=$((PASS + 1))
  assert_size_budget "$t" "$d/CLAUDE.md" "$ENTRY_BYTE_BUDGET"
}

test_project_test_script_wins() {
  local t="init-verify uses the project's own npm test script with tsconfig.json"
  run_test "$t"
  local d; d=$(new_project "pkg-script")
  cat > "$d/package.json" <<'JSON'
{"name":"pkg-script","scripts":{"test":"echo PACKAGE-TEST"}}
JSON
  touch "$d/tsconfig.json"
  (cd "$d" && bash "$REPO_DIR/init-verify.sh" > "$d/verify-output.txt" 2>&1) || true
  PASS=$((PASS + 1))
  assert_grep "$t" "Running: npm test" "$d/verify-output.txt"
  assert_grep "$t" "PACKAGE-TEST" "$d/verify-output.txt"
}

test_release_ref_tagged() {
  local t="install.sh default REF is released: pins agree and the tag exists"
  run_test "$t"
  # README §Releasing pins the version in three places — install.sh REF,
  # package.json, CHANGELOG heading — and then cuts the tag. A bump without
  # the tag is invisible to CI (every e2e passes HARNESS_REF=main) while the
  # README's `curl … | bash` installs without --ref: the clone of the pinned
  # ref fails, and `--update` resolves `latest` to an older release.
  local ref pkg heading
  # grep -o rather than a sed on the literal "${HARNESS_REF:-…}": shellcheck
  # flags a single-quoted $ (SC2016) and CI runs it without a severity floor.
  ref="$(grep -o 'HARNESS_REF:-[^}]*' "$REPO_DIR/install.sh" | head -n 1 | sed 's/^HARNESS_REF:-//')"
  pkg="$(sed -n 's/.*"version": "\([^"]*\)".*/\1/p' "$REPO_DIR/package.json" | head -n 1)"
  heading="$(grep -m 1 '^## v' "$REPO_DIR/CHANGELOG.md" || true)"

  if [ -n "$ref" ] && [ "$ref" = "v$pkg" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install.sh REF '$ref' vs package.json 'v$pkg'")
    echo "    FAIL: install.sh pins '$ref' but package.json says 'v$pkg'"
  fi

  if [ -n "$ref" ] && [ "${heading%% —*}" = "## $ref" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: CHANGELOG heading '$heading' vs '$ref'")
    echo "    FAIL: newest CHANGELOG heading is '$heading', expected '$ref — …'"
  fi

  # The tag itself. A full clone has it locally (fast path, no network); a
  # shallow checkout — CI — does not, so ask the remote rather than fail.
  if [ -n "$ref" ] && git -C "$REPO_DIR" tag -l "$ref" | grep -q .; then
    PASS=$((PASS + 1))
  elif [ -n "$ref" ] && git -C "$REPO_DIR" ls-remote --tags --refs origin \
      "refs/tags/$ref" 2>/dev/null | grep -q .; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: tag ${ref:-<none>} not found locally or on origin")
    echo "    FAIL: tag '$ref' is missing — see README §Releasing, step 3"
  fi
}

test_feature_list_validator() {
  local t="feature_list validator accepts fresh install and rejects invalid files"
  run_test "$t"
  local d; d=$(new_project "fl-validator")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  # fresh install validates clean (text mode)
  if (cd "$d" && python3 harness/tools/validate-feature-list.py harness/feature_list.json > validator.txt 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: validator rejected a fresh feature_list.json")
    echo "    FAIL: validator rejected fresh install"
    return
  fi
  # machine mode: valid
  (cd "$d" && python3 harness/tools/validate-feature-list.py --json harness/feature_list.json > validator.json)
  PASS=$((PASS + 1))
  if python3 - "$d/validator.json" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1]))
assert d["tool"] == "validate-feature-list" and d["protocol"] == 1 and d["valid"] is True and d["errors"] == []
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: validator.json invalid for valid file")
    echo "    FAIL: validator.json wrong shape"
  fi
  # invalid: two in_progress + bad status
  cat > "$d/harness/feature_list.json" <<'EOF'
{
  "project": {"name": "p", "parallel": false, "modules": [], "audit_level": "basic"},
  "features": [
    {"id": 1, "name": "a", "title": "A", "description": "a", "acceptance": [], "status": "in_progress"},
    {"id": 2, "name": "b", "title": "B", "description": "b", "acceptance": [], "status": "in_progress"},
    {"id": 3, "name": "c", "title": "C", "description": "c", "acceptance": [], "status": "nope"}
  ]
}
EOF
  if (cd "$d" && python3 harness/tools/validate-feature-list.py harness/feature_list.json >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: validator accepted two in_progress + bad status")
    echo "    FAIL: validator too permissive"
  else
    PASS=$((PASS + 1))
  fi
  (cd "$d" && python3 harness/tools/validate-feature-list.py --json harness/feature_list.json > invalid.json)
  PASS=$((PASS + 1))
  assert_grep "$t" '"valid": false' "$d/invalid.json"
  # schema file exists in repo and parses
  if python3 -c "import json; json.load(open('$REPO_DIR/templates/feature_list.schema.json'))" 2>/dev/null; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: feature_list.schema.json missing or invalid")
    echo "    FAIL: schema missing/invalid"
  fi
  # part_of: a slice referencing a real parent name validates; a ghost parent is rejected
  cat > "$d/harness/feature_list.json" <<'EOF'
{
  "project": {"name": "p", "parallel": false, "modules": [], "audit_level": "basic"},
  "features": [
    {"id": 1, "name": "orders", "title": "Orders", "description": "parent", "acceptance": [], "status": "pending"},
    {"id": 2, "name": "orders_skeleton", "title": "Skeleton", "description": "slice 1", "acceptance": [], "status": "pending", "part_of": "orders"}
  ]
}
EOF
  if (cd "$d" && python3 harness/tools/validate-feature-list.py harness/feature_list.json >/dev/null 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: validator rejected a valid part_of reference")
    echo "    FAIL: valid part_of rejected"
  fi
  (cd "$d" && python3 harness/tools/validate-feature-list.py --json harness/feature_list.json > slice.json)
  PASS=$((PASS + 1))
  assert_grep "$t" '"valid": true' "$d/slice.json"
  cat > "$d/harness/feature_list.json" <<'EOF'
{
  "project": {"name": "p", "parallel": false, "modules": [], "audit_level": "basic"},
  "features": [
    {"id": 2, "name": "orders_skeleton", "title": "Skeleton", "description": "slice 1", "acceptance": [], "status": "pending", "part_of": "ghost"}
  ]
}
EOF
  if (cd "$d" && python3 harness/tools/validate-feature-list.py harness/feature_list.json >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: validator accepted an unknown part_of")
    echo "    FAIL: ghost part_of accepted"
  else
    PASS=$((PASS + 1))
  fi
  (cd "$d" && python3 harness/tools/validate-feature-list.py --json harness/feature_list.json > ghost.json)
  PASS=$((PASS + 1))
  assert_grep "$t" '"code": "unknown_part_of"' "$d/ghost.json"
}

test_traceability_checker() {
  local t="traceability checker passes full coverage and flags missing R"
  run_test "$t"
  local d; d=$(new_project "trace-check")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  # fixture feature: requirements R1 R2, impl table covers only R1
  mkdir -p "$d/harness/specs/feat-a" "$d/tests"
  cat > "$d/harness/specs/feat-a/requirements.md" <<'EOF'
# Requirements — feat-a

- R1: WHEN the user submits an empty cart, the system SHALL show an error.
- R2: The system SHALL persist the order.
EOF
  cat > "$d/harness/progress/impl_session1.md" <<'EOF'
# Implementation — feat-a
feature: feat-a

| Requirement | Test(s)            | Implementation file(s) | Status |
|-------------|--------------------|------------------------|--------|
| R1          | test_empty_cart    | src/core/cart.py       | done   |
EOF
  cat > "$d/tests/test_cart.py" <<'EOF'
def test_empty_cart():
    assert True
EOF
  if [ ! -f "$d/harness/tools/check-traceability.py" ]; then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: checker not installed")
    echo "    FAIL: harness/tools/check-traceability.py missing"
    return
  fi
  PASS=$((PASS + 1))
  if (cd "$d" && python3 harness/tools/check-traceability.py --feature feat-a > trace.txt 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: checker passed with R2 missing")
    echo "    FAIL: R2 gap not detected"
  else
    PASS=$((PASS + 1))
  fi
  assert_grep "$t" "R2" "$d/trace.txt"
  (cd "$d" && python3 harness/tools/check-traceability.py --feature feat-a --json > trace.json)
  PASS=$((PASS + 1))
  if python3 - "$d/trace.json" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1]))
assert d["tool"] == "check-traceability" and d["protocol"] == 1 and d["verdict"] == "FAIL"
feat = d["features"][0]
assert feat["name"] == "feat-a" and feat["requirements"] == 2 and feat["covered"] == 1
assert any(g["requirement"] == "R2" for g in feat["gaps"])
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: trace.json invalid shape")
    echo "    FAIL: trace.json wrong shape"
  fi
  # fix the table -> PASS (exit 0)
  cat > "$d/harness/progress/impl_session1.md" <<'EOF'
# Implementation — feat-a
feature: feat-a

| Requirement | Test(s)                      | Implementation file(s) | Status |
|-------------|------------------------------|------------------------|--------|
| R1          | test_empty_cart              | src/core/cart.py       | done   |
| R2          | test_empty_cart, test_persist| src/core/orders.py     | done   |
EOF
  cat >> "$d/tests/test_cart.py" <<'EOF'


def test_persist():
    assert True
EOF
  if (cd "$d" && python3 harness/tools/check-traceability.py --feature feat-a --json > trace2.json 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: checker failed after coverage completed")
    echo "    FAIL: complete coverage must pass"
  fi
  assert_grep "$t" '"verdict": "PASS"' "$d/trace2.json"
  # ghost test identifier must fail
  cat > "$d/harness/progress/impl_session1.md" <<'EOF'
feature: feat-a

| Requirement | Test(s)          | Implementation file(s) | Status |
|-------------|------------------|------------------------|--------|
| R1          | test_ghost       | src/core/cart.py       | done   |
| R2          | test_persist     | src/core/orders.py     | done   |
EOF
  if (cd "$d" && python3 harness/tools/check-traceability.py --feature feat-a >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: checker accepted ghost test identifier")
    echo "    FAIL: ghost test not detected"
  else
    PASS=$((PASS + 1))
  fi
  # unresolved semantics: covered row with status != done -> no gap, but unresolved
  cat > "$d/harness/progress/impl_session1.md" <<'EOF'
feature: feat-a

| Requirement | Test(s)          | Implementation file(s) | Status |
|-------------|------------------|------------------------|--------|
| R1          | test_empty_cart  | src/core/cart.py       | done   |
| R2          | test_persist     | src/core/orders.py     | wip    |
EOF
  if (cd "$d" && python3 harness/tools/check-traceability.py --feature feat-a --json > trace3.json); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: wip status row must not fail coverage")
    echo "    FAIL: wip status must not create a gap"
  fi
  if python3 - "$d/trace3.json" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1]))
feat = d["features"][0]
assert feat["gaps"] == [], feat["gaps"]
assert feat["unresolved"] == ["R2"], feat["unresolved"]
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: unresolved must be [\"R2\"] for wip row")
    echo "    FAIL: unresolved wrong shape"
  fi
}

test_traceability_exemption() {
  local t="traceability checker honours 'exempt: <reason>' rows as recorded data"
  run_test "$t"
  local d; d=$(new_project "trace-exempt")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  mkdir -p "$d/harness/specs/feat-a" "$d/tests"
  cat > "$d/harness/specs/feat-a/requirements.md" <<'EOF'
# Requirements — feat-a

- R1: WHEN the user submits an empty cart, the system SHALL show an error.
- R2: The system SHALL persist the order.
- R3: The install guide SHALL list the tool requirement.
EOF
  cat > "$d/harness/progress/impl_session1.md" <<'EOF'
# Implementation — feat-a
feature: feat-a

| Requirement | Test(s)         | Implementation file(s) | Status                              |
|-------------|-----------------|------------------------|-------------------------------------|
| R1          | test_empty_cart | core/cart.py           | done                                |
| R2          | test_persist    | core/orders.py         | done                                |
| R3          | —               | docs/install.md        | exempt: doc-only, checked at review |
EOF
  cat > "$d/tests/test_cart.py" <<'EOF'
def test_empty_cart():
    assert True


def test_persist():
    assert True
EOF
  # The exemption channel is what makes this exit 0: on the previous behaviour
  # R3 was a permanent gap (no test can exist for it) and the verdict was FAIL
  # forever — alarm fatigue, or a fake test identifier.
  if (cd "$d" && python3 harness/tools/check-traceability.py --feature feat-a > trace.txt 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: exempt row still fails the checker")
    echo "    FAIL: a reasoned exemption must not fail the run"
  fi
  assert_grep "$t" "2/3 requirements covered, 1 exempt" "$d/trace.txt"
  assert_grep "$t" "\[EXEMPT\] R3: doc-only, checked at review" "$d/trace.txt"
  assert_no_grep "$t" "\[GAP\]" "$d/trace.txt"
  (cd "$d" && python3 harness/tools/check-traceability.py --feature feat-a --json > trace.json)
  PASS=$((PASS + 1))
  if python3 - "$d/trace.json" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1]))
assert d["verdict"] == "PASS"
feat = d["features"][0]
assert feat["requirements"] == 3 and feat["covered"] == 2
assert feat["exempted"] == [{"requirement": "R3", "reason": "doc-only, checked at review"}]
assert feat["gaps"] == [] and feat["unresolved"] == []
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: exempt.json invalid shape")
    echo "    FAIL: exempted/gaps/unresolved wrong shape"
  fi
  # A bare `exempt` is not an exemption: the cheapest way out must still cost
  # a sentence a reviewer can reject.
  sed -i 's/exempt: doc-only, checked at review/exempt/' "$d/harness/progress/impl_session1.md"
  if (cd "$d" && python3 harness/tools/check-traceability.py --feature feat-a > trace2.txt 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: bare 'exempt' accepted")
    echo "    FAIL: exemption without a reason must fail"
  else
    PASS=$((PASS + 1))
  fi
  assert_grep "$t" "R3" "$d/trace2.txt"
  assert_grep "$t" "write 'exempt: <why>'" "$d/trace2.txt"
}

test_evals_fixtures() {
  local t="evals fixtures: checker verdicts match EXPECTED outcomes"
  run_test "$t"
  if [ ! -d "$REPO_DIR/evals-fixtures" ]; then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: evals-fixtures missing")
    echo "    FAIL: evals-fixtures does not exist"
    return
  fi
  PASS=$((PASS + 1))
  local d; d=$(new_project "evals-fx")
  (cd "$d" && "$INIT" --tool=opencode >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  # 01: full coverage -> PASS
  cp -r "$REPO_DIR/evals-fixtures/01-traceability-clean/project/." "$d/"
  # Ensure feature: attribution (added by remediation)
  if ! grep -qi '^feature:' "$d/harness/progress/impl_session1.md" 2>/dev/null; then
    sed -i '1a feature: feat-a' "$d/harness/progress/impl_session1.md" 2>/dev/null || true
  fi
  if (cd "$d" && python3 harness/tools/check-traceability.py --feature feat-a --json > r1.json 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: fixture 01 should PASS")
    echo "    FAIL: fixture 01 verdict"
  fi
  assert_grep "$t" '"verdict": "PASS"' "$d/r1.json"
  # 02: gap -> FAIL
  rm -rf "$d/harness" "$d/tests"
  (cd "$d" && "$INIT" --force --tool=opencode >/dev/null)
  cp -r "$REPO_DIR/evals-fixtures/02-traceability-gap/project/." "$d/"
  if (cd "$d" && python3 harness/tools/check-traceability.py --feature feat-a --json > r2.json 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: fixture 02 should FAIL")
    echo "    FAIL: fixture 02 verdict"
  else
    PASS=$((PASS + 1))
  fi
  assert_grep "$t" '"verdict": "FAIL"' "$d/r2.json"
  # 03: planted bug fixture is self-describing (structural check only)
  assert_file "$t" "$REPO_DIR/evals-fixtures/03-planted-security-bug/EXPECTED.md"
  assert_file "$t" "$REPO_DIR/evals-fixtures/03-planted-security-bug/project/src/core/db.py"
  assert_grep "$t" "REJECT" "$REPO_DIR/evals-fixtures/03-planted-security-bug/EXPECTED.md"
}

test_force_modules_replace_sections() {
  local t="--force with modules replaces injected sections and preserves user state"
  run_test "$t"
  local d; d=$(new_project "force-modules")
  touch "$d/requirements.txt"
  (cd "$d" && "$INIT" --tool=claude --modules=security-audit,performance-benchmarks --audit-level=standard >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: first install failed"); return
  }
  PASS=$((PASS + 1))
  # simulate user state created after install
  echo '{"my_func": {"mean_ms": 12.5}}' > "$d/harness/baselines.json"
  mkdir -p "$d/harness/decisions"
  echo "# ADR-001" > "$d/harness/decisions/adr-001.md"
  (cd "$d" && "$INIT" --force --tool=claude --modules=security-audit,performance-benchmarks --audit-level=standard >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: force install failed"); return
  }
  PASS=$((PASS + 1))
  # sections replaced, not duplicated
  assert_count "$t" "harness:module:security-audit:start" "$d/docs/verification.md" 1
  assert_count "$t" "harness:module:performance-benchmarks:start" "$d/docs/verification.md" 1
  assert_count "$t" "harness:module:audit-checkpoint:start" "$d/harness/CHECKPOINTS.md" 1
  # user state preserved
  assert_grep "$t" '"my_func"' "$d/harness/baselines.json"
  assert_file "$t" "$d/harness/decisions/adr-001.md"
}

test_force_switch_modules_metadata() {
  local t="--force with a different module set refreshes feature_list metadata"
  run_test "$t"
  local d; d=$(new_project "force-switch-mods")
  touch "$d/requirements.txt"
  (cd "$d" && "$INIT" --tool=opencode --modules=security-audit,performance-benchmarks --audit-level=strict >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: first install failed"); return
  }
  PASS=$((PASS + 1))
  (cd "$d" && "$INIT" --force --tool=opencode --modules=architecture-catalog --audit-level=basic >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: force install failed"); return
  }
  PASS=$((PASS + 1))
  # metadata refreshed to the new selection
  assert_grep "$t" '"architecture-catalog"' "$d/harness/feature_list.json"
  assert_count "$t" '"performance-benchmarks"' "$d/harness/feature_list.json" 0
  assert_grep "$t" '"audit_level": "basic"' "$d/harness/feature_list.json"
  # unselected append-section content is gone (base files re-copied clean, not re-injected)
  assert_count "$t" "harness:module:security-audit:start" "$d/docs/verification.md" 0
  assert_count "$t" "harness:module:audit-checkpoint:start" "$d/harness/CHECKPOINTS.md" 0
}

test_wekan_tickets_tool_dst() {
  local t="wekan-tickets installs the skill for the chosen tool and preserves config"
  run_test "$t"
  # claude variant
  local d; d=$(new_project "wekan-claude")
  (cd "$d" && "$INIT" --tool=claude --modules=wekan-tickets >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: claude install failed"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/.claude/skills/wekan-tasks/SKILL.md"
  assert_no_file "$t" "$d/.opencode/skill/wekan-tasks/SKILL.md"
  assert_file "$t" "$d/harness/wekan.json"
  if python3 - "$d/harness/wekan.json" <<'PYEOF' >/dev/null 2>&1; then
import json, sys
raw = open(sys.argv[1]).read()
data = json.loads(raw)
for key in ("url", "list_map", "credentials_file", "enabled"):
    assert key in data, f"missing key: {key}"
assert "WEKAN_API_BEARER_TOKEN" not in raw, "secrets must not be in wekan.json"
assert "WEKAN_API_USER_ID" not in raw, "secrets must not be in wekan.json"
sys.exit(0)
PYEOF
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: wekan.json invalid or contains secrets")
    echo "    FAIL: wekan.json invalid or contains secrets"
  fi
  # preserved as user state under --force
  echo '{"custom": true}' > "$d/harness/wekan.json"
  (cd "$d" && "$INIT" --force --tool=claude --modules=wekan-tickets >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: force install failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" '"custom": true' "$d/harness/wekan.json"
  assert_file "$t" "$d/.claude/skills/wekan-tasks/SKILL.md"
  # opencode variant
  local d2; d2=$(new_project "wekan-opencode")
  (cd "$d2" && "$INIT" --tool=opencode --modules=wekan-tickets >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: opencode install failed"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d2/.opencode/skill/wekan-tasks/SKILL.md"
  assert_no_file "$t" "$d2/.claude/skills/wekan-tasks/SKILL.md"
}

test_remote_install() {
  local t="install.sh bootstraps a fresh project from a local clone"
  run_test "$t"
  local d; d=$(new_project "remote")
  if HARNESS_REPO_URL="$REPO_DIR" HARNESS_REF=main \
       bash "$REPO_DIR/install.sh" --tool=claude --dest "$d" > "$d/out.txt" 2>&1; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install.sh exited non-zero")
    echo "    FAIL: see $d/out.txt"
    return
  fi
  assert_file "$t" "$d/HARNESS.md"
  assert_file "$t" "$d/CLAUDE.md"
  assert_grep "$t" "^Next: claude" "$d/out.txt"
  assert_count "$t" "^Next:" "$d/out.txt" 1
}

test_update_requires_harness() {
  local t="--update without an installed harness is refused"
  run_test "$t"
  local d; d=$(new_project "update-empty")
  if (cd "$d" && "$INIT" --update >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --update succeeded on an empty project")
    echo "    FAIL: --update must fail when no harness is installed"
  else
    PASS=$((PASS + 1))
  fi
}

test_update_flow() {
  local t="--update re-applies stored config and preserves user state"
  run_test "$t"
  local d; d=$(new_project "update-flow")
  (cd "$d" && "$INIT" --tool=opencode --modules=decision-memory --audit-level=standard >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: initial install failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" '"harness_version"' "$d/harness/feature_list.json"
  assert_grep "$t" ', `' "$d/HARNESS.md"
  echo "user state" > "$d/harness/progress/impl_marker.md"
  local out
  if out="$(cd "$d" && "$INIT" --update 2>&1)"; then
    PASS=$((PASS + 1))
  else
    printf '%s\n' "$out" > "$d/update.log"
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --update exited non-zero")
    echo "    FAIL: see $d/update.log"
    return
  fi
  printf '%s\n' "$out" > "$d/update.log"
  # Same repo state → same resolved version → the repair branch of the report.
  assert_grep "$t" "repairing harness-managed" "$d/update.log"
  assert_grep "$t" '"decision-memory"' "$d/harness/feature_list.json"
  assert_grep "$t" '"audit_level": "standard"' "$d/harness/feature_list.json"
  assert_file "$t" "$d/harness/decisions/_template.md"
  assert_file "$t" "$d/harness/progress/impl_marker.md"
  assert_file "$t" "$d/AGENTS.md"
}

test_remote_update() {
  local t="install.sh --update refreshes an installed project from a local clone"
  run_test "$t"
  local d; d=$(new_project "remote-update")
  if HARNESS_REPO_URL="$REPO_DIR" HARNESS_REF=main \
       bash "$REPO_DIR/install.sh" --tool=claude --dest "$d" > "$d/install.txt" 2>&1; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: initial install failed")
    echo "    FAIL: see $d/install.txt"
    return
  fi
  echo "user state" > "$d/harness/progress/impl_marker.md"
  if HARNESS_REPO_URL="$REPO_DIR" HARNESS_REF=main \
       bash "$REPO_DIR/install.sh" --update --dest "$d" > "$d/update.txt" 2>&1; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: update failed")
    echo "    FAIL: see $d/update.txt"
    return
  fi
  assert_grep "$t" "repairing harness-managed" "$d/update.txt"
  assert_file "$t" "$d/harness/progress/impl_marker.md"
  assert_grep "$t" '"harness_version"' "$d/harness/feature_list.json"
  assert_file "$t" "$d/HARNESS.md"
}

test_update_reinjects_modules() {
  local t="--update re-injects module sections even when the stored array is multi-line"
  run_test "$t"
  local d; d=$(new_project "update-reinject")
  (cd "$d" && "$INIT" --tool=opencode --modules=security-audit,gauntlet >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: initial install failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "harness:module:security-audit:start" "$d/docs/verification.md"
  assert_grep "$t" "harness:module:audit-checkpoint:start" "$d/harness/CHECKPOINTS.md"
  # The trigger: reformat the stored array the way a pretty-printer does
  # (json.dumps indent=2). The line-scoped sed this update used to read with
  # matched nothing on that shape, MODULES_SELECTED came out empty, the
  # unconditional template copies wiped the sections and the run still exited 0.
  python3 - "$d" <<'PY' || {
import json, sys, pathlib
p = pathlib.Path(sys.argv[1]) / "harness" / "feature_list.json"
d = json.loads(p.read_text(encoding="utf-8"))
p.write_text(json.dumps(d, indent=2) + "\n", encoding="utf-8")
PY
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: could not reformat feature_list.json"); return
  }
  PASS=$((PASS + 1))
  cp "$d/docs/verification.md" "$d/verification.before-update.md"
  if (cd "$d" && "$INIT" --update > "$d/update.log" 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --update exited non-zero")
    printf '%s\n' "$(tail -5 "$d/update.log")"
    return
  fi
  assert_grep "$t" "re-applying stored modules: security-audit gauntlet" "$d/update.log"
  if cmp -s "$d/docs/verification.md" "$d/verification.before-update.md"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: docs/verification.md changed across --update")
    echo "    FAIL: module section content was lost or altered"
  fi
  assert_grep "$t" "harness:module:security-audit:start" "$d/docs/verification.md"
  assert_grep "$t" "harness:module:audit-checkpoint:start" "$d/harness/CHECKPOINTS.md"
}

test_update_warns_on_undeclared_module_block() {
  local t="--update warns before a copy drops a module section nothing will re-inject"
  run_test "$t"
  local d; d=$(new_project "update-undeclared")
  (cd "$d" && "$INIT" --tool=opencode --modules=security-audit >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: initial install failed"); return
  }
  PASS=$((PASS + 1))
  # Hand-declare the module away: its section in docs/verification.md is now
  # undeclared data the update will not re-inject — legitimate, but it must be
  # announced, not disappear silently.
  python3 - "$d" <<'PY' || {
import json, sys, pathlib
p = pathlib.Path(sys.argv[1]) / "harness" / "feature_list.json"
d = json.loads(p.read_text(encoding="utf-8"))
d["project"]["modules"] = []
p.write_text(json.dumps(d, indent=2) + "\n", encoding="utf-8")
PY
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: could not clear modules"); return
  }
  PASS=$((PASS + 1))
  if (cd "$d" && "$INIT" --update > "$d/update.log" 2>&1); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: --update exited non-zero")
    printf '%s\n' "$(tail -5 "$d/update.log")"
    return
  fi
  assert_grep "$t" "drops its 'security-audit' section" "$d/update.log"
  assert_grep "$t" "docs/verification.md" "$d/update.log"
}

test_architecture_selection() {
  local t="--architecture selects templates, records the choice, rejects unknown names"
  run_test "$t"
  local d; d=$(new_project "arch-sel")
  touch "$d/requirements.txt"
  (cd "$d" && "$INIT" --tool=claude --architecture=hexagonal >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "Hexagonal" "$d/docs/architecture.md"
  assert_grep "$t" "harness:module:architecture:start" "$d/docs/conventions.md"
  assert_grep "$t" '"architecture": "hexagonal"' "$d/harness/feature_list.json"
  assert_grep "$t" "pytest with fixtures" "$d/docs/conventions.md"
  local d2; d2=$(new_project "arch-bad")
  if (cd "$d2" && "$INIT" --tool=claude --architecture=nope >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: unknown architecture accepted")
    echo "    FAIL: --architecture=nope must be rejected"
  else
    PASS=$((PASS + 1))
  fi
}

test_update_modules_and_docs() {
  local t="--update: add/remove modules over time; customized docs preserved"
  run_test "$t"
  local d; d=$(new_project "mod-evolve")
  (cd "$d" && "$INIT" --tool=opencode --modules=decision-memory >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: initial install failed"); return
  }
  PASS=$((PASS + 1))
  local before after
  before="$(md5sum "$d/docs/conventions.md" | cut -d' ' -f1)"
  (cd "$d" && "$INIT" --update >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: plain update failed"); return
  }
  after="$(md5sum "$d/docs/conventions.md" | cut -d' ' -f1)"
  if [ "$before" = "$after" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: generated conventions changed on plain update")
    echo "    FAIL: self-heal must keep generated content stable"
  fi
  (cd "$d" && "$INIT" --update --add-modules=log-reader >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: add-modules failed"); return
  }
  PASS=$((PASS + 1))
  assert_file "$t" "$d/docs/log-reader-protocol.md"
  assert_grep "$t" '"log-reader"' "$d/harness/feature_list.json"
  assert_grep "$t" '"decision-memory"' "$d/harness/feature_list.json"
  echo "my custom rule" >> "$d/docs/conventions.md"
  (cd "$d" && "$INIT" --update --architecture=clean >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: architecture switch failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "my custom rule" "$d/docs/conventions.md"
  assert_grep "$t" "harness:module:architecture:start" "$d/docs/conventions.md"
  assert_grep "$t" "Clean" "$d/docs/architecture.md"
  (cd "$d" && "$INIT" --update --remove-modules=log-reader >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: remove-modules failed"); return
  }
  PASS=$((PASS + 1))
  assert_no_file "$t" "$d/docs/log-reader-protocol.md"
  assert_grep "$t" '"decision-memory"' "$d/harness/feature_list.json"
  if grep -q '"log-reader"' "$d/harness/feature_list.json"; then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: removed module still recorded")
    echo "    FAIL: log-reader must be gone from feature_list.json"
  else
    PASS=$((PASS + 1))
  fi
}

test_non_tty_no_prompts() {
  local t="non-TTY stdin installs with defaults and prints no menus"
  run_test "$t"
  local d; d=$(new_project "notty-defaults")
  local out
  out="$(cd "$d" && timeout 10 "$INIT" </dev/null 2>&1)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  printf '%s\n' "$out" > "$d/init-output.txt"
  assert_count "$t" "Select modules" "$d/init-output.txt" 0
  assert_count "$t" "Choice \[c/o\]" "$d/init-output.txt" 0
  assert_count "$t" "Choice \[1/2/3" "$d/init-output.txt" 0
  assert_count "$t" "Which AI tool" "$d/init-output.txt" 0
  assert_grep "$t" "No TTY detected" "$d/init-output.txt"
  assert_grep "$t" '"modules": \[\]' "$d/harness/feature_list.json"
  assert_grep "$t" '"audit_level": "basic"' "$d/harness/feature_list.json"
  assert_file "$t" "$d/CLAUDE.md"
  assert_harness_layout "$t" "$d"
  assert_grep "$t" "Installed with \[harness\]" "$d/HARNESS.md"

  local t2="non-TTY with explicit flags skips TTY defaults cleanly"
  run_test "$t2"
  d=$(new_project "notty-flags")
  out="$(cd "$d" && timeout 10 "$INIT" --tool=opencode --modules=decision-memory --audit-level=standard </dev/null 2>&1)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t2: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  printf '%s\n' "$out" > "$d/init-output.txt"
  assert_count "$t2" "Select modules" "$d/init-output.txt" 0
  assert_count "$t2" "Choice \[c/o\]" "$d/init-output.txt" 0
  assert_count "$t2" "Choice \[1/2/3" "$d/init-output.txt" 0
  assert_file "$t2" "$d/AGENTS.md"
  assert_grep "$t2" '"decision-memory"' "$d/harness/feature_list.json"
  assert_grep "$t2" '"audit_level": "standard"' "$d/harness/feature_list.json"
}

test_backup_gitignore() {
  local t="install and --update keep a single harness/backup/ gitignore entry"
  run_test "$t"
  # Backups are session scratch: git has the originals, and untracked backup
  # dirs show as perpetual ?? noise in a consumer's git status. The entry is
  # appended once (the grep -qxF guard) on every install and update.
  local d; d=$(new_project "backup-ignore")
  (cd "$d" && "$INIT" --tool=opencode --modules=security-audit >/dev/null) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: initial install failed"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t" "harness/backup/" "$d/.gitignore"
  assert_count "$t" "harness/backup/" "$d/.gitignore" 1
  (cd "$d" && "$INIT" --update >/dev/null 2>&1) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: update failed"); return
  }
  PASS=$((PASS + 1))
  assert_count "$t" "harness/backup/" "$d/.gitignore" 1
}

test_collision_backup() {
  local t="collision: fresh install over a foreign AGENTS.md aborts without --backup (non-TTY)"
  run_test "$t"
  local d; d=$(new_project "collide-refuse")
  printf '# My own agents rules\n' > "$d/AGENTS.md"
  if (cd "$d" && "$INIT" --tool=opencode </dev/null >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: install should abort on collision")
    echo "    FAIL: install proceeded over a foreign AGENTS.md without --backup"
    return
  fi
  PASS=$((PASS + 1))
  assert_grep "$t" "^# My own agents rules" "$d/AGENTS.md"
  assert_no_dir "$t" "$d/harness"

  local t2="collision: --backup moves foreign files aside and installs fresh"
  run_test "$t2"
  d=$(new_project "collide-backup")
  printf '# My own agents rules\n' > "$d/AGENTS.md"
  mkdir -p "$d/docs"
  printf 'custom specs content\n' > "$d/docs/specs.md"
  local out
  out="$(cd "$d" && "$INIT" --tool=opencode --backup </dev/null 2>&1)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t2: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  printf '%s\n' "$out" > "$d/init-output.txt"
  assert_grep "$t2" "Backed up 2 path" "$d/init-output.txt"
  local bak
  bak="$(find "$d/harness/backup" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  assert_grep "$t2" "^# My own agents rules" "$bak/AGENTS.md"
  assert_grep "$t2" "custom specs content" "$bak/docs/specs.md"
  assert_grep "$t2" "^# AGENTS.md — Navigation map" "$d/AGENTS.md"
  assert_grep "$t2" "^# Spec Driven Development" "$d/docs/specs.md"

  local t3="collision: --backup=DIR honors a custom backup directory"
  run_test "$t3"
  d=$(new_project "collide-custom-dir")
  printf '# My own agents rules\n' > "$d/AGENTS.md"
  (cd "$d" && "$INIT" --tool=opencode --backup="$d/keep-old" </dev/null >/dev/null 2>&1) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t3: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t3" "^# My own agents rules" "$d/keep-old/AGENTS.md"
  assert_no_dir "$t3" "$d/harness/backup"

  local t4="collision is tool-aware: AGENTS.md coexists with a claude install"
  run_test "$t4"
  d=$(new_project "collide-toolaware")
  printf '# My own agents rules\n' > "$d/AGENTS.md"
  (cd "$d" && "$INIT" --tool=claude </dev/null >/dev/null 2>&1) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t4: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  assert_grep "$t4" "^# My own agents rules" "$d/AGENTS.md"
  assert_no_dir "$t4" "$d/harness/backup"
  assert_file "$t4" "$d/CLAUDE.md"

  local t5="force: customized CLAUDE.md is backed up, untouched files are not"
  run_test "$t5"
  d=$(new_project "force-backup")
  (cd "$d" && "$INIT" --tool=claude </dev/null >/dev/null 2>&1) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t5: first install failed"); return
  }
  printf 'my custom note\n' >> "$d/CLAUDE.md"
  (cd "$d" && "$INIT" --force </dev/null >/dev/null 2>&1) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t5: --force failed"); return
  }
  PASS=$((PASS + 1))
  bak="$(find "$d/harness/backup" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  assert_grep "$t5" "my custom note" "$bak/CLAUDE.md"
  assert_no_grep "$t5" "my custom note" "$d/CLAUDE.md"
  assert_no_file "$t5" "$bak/AGENTS.md"

  local t6="force on an untouched install creates no backup noise"
  run_test "$t6"
  d=$(new_project "force-clean")
  (cd "$d" && "$INIT" --tool=claude </dev/null >/dev/null 2>&1) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t6: first install failed"); return
  }
  (cd "$d" && "$INIT" --force </dev/null >/dev/null 2>&1) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t6: --force failed"); return
  }
  PASS=$((PASS + 1))
  assert_no_dir "$t6" "$d/harness/backup"

  local t7="collision prompt: 'n' aborts, 'y' backs up and continues (TTY)"
  run_test "$t7"
  d=$(new_project "collide-tty-n")
  printf '# My own agents rules\n' > "$d/AGENTS.md"
  # Feed the module menu, architecture picker and audit prompt (all default)
  # before the collision prompt.
  if (cd "$d" && printf '\n\n\nn\n' | HARNESS_FORCE_TTY=1 "$INIT" --tool=opencode >/dev/null 2>&1); then
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t7: 'n' should abort")
    return
  fi
  PASS=$((PASS + 1))
  assert_grep "$t7" "^# My own agents rules" "$d/AGENTS.md"
  assert_no_dir "$t7" "$d/harness"

  d=$(new_project "collide-tty-y")
  printf '# My own agents rules\n' > "$d/AGENTS.md"
  (cd "$d" && printf '\n\n\ny\n' | HARNESS_FORCE_TTY=1 "$INIT" --tool=opencode >/dev/null 2>&1) || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t7: 'y' should continue"); return
  }
  PASS=$((PASS + 1))
  bak="$(find "$d/harness/backup" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  assert_grep "$t7" "^# My own agents rules" "$bak/AGENTS.md"
  assert_grep "$t7" "^# AGENTS.md — Navigation map" "$d/AGENTS.md"
}

test_badge_suggestion() {
  local t="badge suggested when README.md lacks it; never written into the file"
  run_test "$t"

  # README without the badge → suggestion on stdout, file untouched.
  local d; d=$(new_project "badge-missing")
  printf '# My Project\n\nSome intro text.\n' > "$d/README.md"
  local out
  out="$(cd "$d" && "$INIT" --tool=opencode </dev/null 2>&1)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  printf '%s\n' "$out" > "$d/init-output.txt"
  assert_grep "$t" "Tip: consider adding the badge" "$d/init-output.txt"
  assert_grep "$t" "raw.githubusercontent.com/jordimarsal/harness/main/assets/badge.svg" "$d/init-output.txt"
  assert_grep "$t" "^# My Project" "$d/README.md"
  assert_no_grep "$t" "badge.svg" "$d/README.md"

  # README already badged → no suggestion (idempotent across --update).
  local t2="badge already present → no suggestion"
  run_test "$t2"
  d=$(new_project "badge-present")
  printf '# My Project\n\n[![built with harness](https://raw.githubusercontent.com/jordimarsal/harness/main/assets/badge.svg)](https://github.com/jordimarsal/harness)\n' > "$d/README.md"
  out="$(cd "$d" && "$INIT" --tool=opencode </dev/null 2>&1)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t2: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  printf '%s\n' "$out" > "$d/init-output.txt"
  assert_count "$t2" "Tip: consider adding the badge" "$d/init-output.txt" 0

  # No README at all → no suggestion, no failure.
  local t3="no README → no badge suggestion"
  run_test "$t3"
  d=$(new_project "badge-no-readme")
  out="$(cd "$d" && "$INIT" --tool=opencode </dev/null 2>&1)" || {
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$t3: init.sh exited non-zero"); return
  }
  PASS=$((PASS + 1))
  printf '%s\n' "$out" > "$d/init-output.txt"
  assert_count "$t3" "Tip: consider adding the badge" "$d/init-output.txt" 0
  assert_no_file "$t3" "$d/README.md"
}

# ── Main ───────────────────────────────────────────────
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/harness-test-XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT

test_claude_mode_typescript
test_opencode_mode_generic
test_interactive_prompt
test_invalid_tool_rejected
test_interactive_module_menu
test_reinstall_refused
test_force_reinstall_preserves_state
test_force_switch_tool
test_verify_script_runs
test_python_stack
test_python_uv_default
test_go_stack
test_gdscript_stack
test_conventional_commits
test_module_manifests_valid
test_modules_install
test_default_install_no_modules
test_invalid_module_rejected
test_invalid_audit_level_rejected
test_module_filtered_by_stack
test_log_reader_module
test_sonarqube_module
test_vertical_slices_module
test_clarity_module
test_project_scanner_module
test_security_audit_module
test_security_audit_go_stack
test_security_audit_gdscript_stack
test_gauntlet_module
test_modules_install_strict
test_audit_json_output
test_bench_json_output
test_scan_json_output
test_protocol_json_contract
test_scan_excluded_ancestor
test_commit_tool
test_entry_file_hard_rules
test_entry_file_byte_budget
test_project_test_script_wins
test_release_ref_tagged
test_feature_list_validator
test_traceability_checker
test_traceability_exemption
test_evals_fixtures
test_force_modules_replace_sections
test_wekan_tickets_tool_dst
test_remote_install
test_update_requires_harness
test_update_flow
test_update_reinjects_modules
test_update_warns_on_undeclared_module_block
test_backup_gitignore
test_remote_update
test_architecture_selection
test_update_modules_and_docs
test_non_tty_no_prompts
test_force_switch_modules_metadata
test_badge_suggestion
test_collision_backup
test_hybrid_opencode
test_hybrid_persists_through_update
test_hybrid_switch_back_to_full
test_hybrid_claude
test_hybrid_invalid_workflow_rejected
test_project_block_preserved_on_update
test_project_block_no_backup_noise
test_project_block_outside_edits_backed_up
test_project_block_fresh_install_empty

echo ""
echo "────────────────────────────────────────"
echo "PASS: $PASS  FAIL: $FAIL"
if [ $FAIL -gt 0 ]; then
  printf 'Failed:\n'
  printf '  - %s\n' "${FAILED_NAMES[@]}"
  exit 1
fi
exit 0
