#!/usr/bin/env bash
# tests/e2e-gdscript.sh — R11 end-to-end for the gdscript stack (requires godot).
# Builds a minimal real Godot project (project.godot + bare main scene),
# installs harness on it and runs the copied gate: the test block must execute
# the real `godot --headless --path . --quit` smoke and pass. The gdUnit4 tier
# is documented and verified in the first real project (alquimicat), not here.
# Exit codes: 0 = e2e green · 1 = verification failed · 2 = godot not on PATH.
set -u
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
INIT="$REPO_DIR/init.sh"
PASS=0; FAIL=0
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

command -v godot >/dev/null 2>&1 || {
  echo "FAIL: godot is not on PATH — this e2e requires the real toolchain (https://godotengine.org/download)"
  exit 2
}
echo "Godot toolchain: $(godot --version | tail -1)"

d="$TMP_ROOT/e2e-gd"
mkdir -p "$d/ui"
cd "$d" || exit 1

cat > project.godot <<'EOF'
; Engine configuration file.
config_version=5

[application]

config/name="e2e-gd"
config/features=PackedStringArray("4.7")
run/main_scene="res://ui/main.tscn"
EOF

cat > ui/main.tscn <<'EOF'
[gd_scene format=3 uid="uid://e2emain"]

[node name="Main" type="Node"]
EOF

t="gdscript stack e2e: install detects, wires commands, gate runs the real smoke"
echo "=== $t ==="
if bash "$INIT" --tool=opencode > install.log 2>&1; then
  PASS=$((PASS + 1))
else
  echo "FAIL: install exited non-zero"; tail -n 20 install.log; exit 1
fi
grep -q "Detected stack: gdscript" install.log || { echo "FAIL: stack not detected as gdscript"; exit 1; }
grep -qF 'godot --headless --path . --quit' opencode.json || { echo "FAIL: test command not wired"; exit 1; }
PASS=$((PASS + 2))

if ./harness/init.sh > gate.log 2>&1; then
  PASS=$((PASS + 1))
else
  echo "FAIL: copied gate did not pass (test block must run the smoke green)"
  tail -n 30 gate.log
  exit 1
fi

# The engine must have actually executed (its banner lands in the gate log).
grep -q "Godot Engine" gate.log || {
  echo "FAIL: gate log shows no evidence of the godot run"; tail -n 30 gate.log; exit 1
}
PASS=$((PASS + 1))

echo ""
echo "gdscript-stack e2e: PASS: $PASS  FAIL: $FAIL"
exit 0
