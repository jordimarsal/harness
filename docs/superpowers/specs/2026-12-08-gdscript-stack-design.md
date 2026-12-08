# Design: GDScript as the 9th supported stack

**Date:** 2026-12-08
**Status:** Approved (Spec Gate — maintainer, 2026-12-08)
**Source:** motivation: draft 13 *alquimicat* — a Godot 4 idle game (economia,
destil·lació, prestige) must be born inside the harness protocol like every
other project. The conventions chunk is the safety net that keeps agent
dispatches writing idiomatic GDScript instead of translated Java/Python.
**Approved decisions (user, 2026-12-08):** gdUnit4 as the reference test
runner; local toolchain install (Godot 4.7.2 headless + gdtoolkit); generic
skeleton scaffold (no game-specific files).
**Canonical home of this spec:** harness repo. farga-core, buildwright and
farga carry the wiring described in §5 and reference this document.

## 1. Goal

Add stack `gdscript` with the same surface every other stack has: detection,
test/build commands (gdUnit4 when vendored, engine smoke-load otherwise), a
language conventions chunk, a security-audit branch, module-manifest
compatibility, the Claude hybrid template, traceability test recognition,
docs and version bump — plus the cross-repo wiring: `farga-core` scaffold of
the house `res://` layout, `buildwright` command allowlist, `farga` wizard
language option. No new mechanisms — a direct application of the existing
stack architecture (`detect_stack` → conventions composition → module
stacks), repeated in three satellite repos.

## 2. Requirements — harness (canonical)

- **R1 — detection.** WHEN `init.sh` runs in a directory containing
  `project.godot` at the root and no higher-priority marker, the system SHALL
  detect stack `gdscript`.
- **R2 — commands.** WHEN the detected stack is `gdscript`, `init.sh` SHALL
  set the test command conditionally: IF `addons/gdUnit4/runtest.sh` exists,
  `TEST_CMD="./addons/gdUnit4/runtest.sh -a res://tests"`; OTHERWISE
  `TEST_CMD="godot --headless --path . --quit"` (engine smoke-load: a project
  that does not parse does not pass). `BUILD_CMD` stays empty — Godot has no
  build step; exports are project-specific and stay out of the gate.
- **R3 — conventions generation.** WHEN the detected stack is `gdscript`,
  `docs/conventions.md` SHALL be generated from
  `templates/conventions/gdscript.md` via the existing `generate_conventions`,
  containing the six marked sections (`style`, `naming`, `structure`,
  `tests`, `errors`, `quality`).
- **R4 — conventions content.** The chunk SHALL encode, at minimum:
  (a) `gdformat` non-negotiable (line length 100) + `gdlint` zero warnings,
  `# gdlint:disable` needs a why-comment;
  (b) static typing where the language allows — typed signatures, typed
  variables, typed arrays; `Variant` only at true dynamic edges (JSON, saves);
  (c) layering: `core/` pure `RefCounted` domain (no `Node`, no scene tree,
  deterministic), `app/` use-case services + ports, `ui/` scenes bind and
  render; dependencies injected via `_init` — string node lookups stay in
  `ui/` (`@onready` never in `core/`/`app/`);
  (d) naming: files `snake_case.gd`, classes `PascalCase`, members
  `snake_case`, constants `CONSTANT_CASE`, signals past tense; autoloads
  named as services, never `Globals`/`Utils`; private members `_`-prefixed;
  (e) structure: the house `res://` layout (core/defs, app, ui, data,
  locale, assets, tests); `core/` imports nothing from `app/`/`ui/`; `ui/`
  never touches balance numbers — it renders what `app/` returns; one scene
  per screen/room with thin binding scripts;
  (f) tests: `tests/test_*.gd` extending `GdUnitTestSuite` (gdUnit4);
  `./addons/gdUnit4/runtest.sh -a res://tests` green headless is part of
  done; `core/` classes get scene-tree-free unit tests; GUT documented as the
  alternative with the mapping (`extends GutTest`);
  (g) errors: `push_error` + early return for recoverables; `assert()` only
  for shipping invariants; ignored Godot error codes (`if error != OK`) are
  review-blocking; save/JSON shape validated at the port
  (`app/save_repository.gd`) — corrupted saves fail loudly and keep the last
  good save;
  (h) i18n: all user-facing strings via `tr()` from `locale/strings.csv`;
  balance numbers live in `data/balance.json` loaded through `core/defs/` —
  never literals in scripts.
- **R5 — dependency scan.** WHEN `audit-security.sh` runs with stack
  `gdscript`, it SHALL record a SKIPPED dependency-scan entry explaining that
  Godot has no package manager — addons are vendored under `addons/` and MUST
  be reviewed at the gate (both text and `--json` modes). There is no
  `govulncheck` analog to execute; the honest state is skip-with-reason, never
  a fake clean.
- **R6 — SAST.** WHEN stack is `gdscript`, the audit SHALL emit hint lines for
  `gdlint` (executes when gdtoolkit is on PATH) and `godot --headless --check-only`
  style parse checks (hint only).
- **R7 — manifests.** The 11 stack-enumerating module manifests SHALL include
  `"gdscript"`. `project-scanner` SHALL remain python-only.
- **R8 — Claude hybrid.** WHEN installed with `--hybrid` on a Godot project,
  `CLAUDE.md` SHALL be copied from `templates/stacks/gdscript/CLAUDE.md.tpl`
  (generic base + `## Stack: GDScript (Godot 4)` section), within the existing
  `STACK_TPL_BUDGET` (7000 bytes).
- **R9 — traceability.** `templates/tools/check-traceability.py` SHALL
  recognize GDScript tests: scan `tests/**/*.gd` for `func <identifier>(`
  definitions, mirroring the Go helper (root-scoped rglob, `.git`/
  `node_modules` excluded).
- **R10 — tests, toolchain optional.** `tests/test-install.sh` SHALL gain
  `test_gdscript_stack` (fixture: `new_project` + `touch project.godot` →
  detected stack, smoke TEST_CMD present, generated conventions contain the
  six gdscript sections) and `test_security_audit_gdscript_stack` (no
  `gdlint`/`godot` on PATH → JSON `skipped` mentions them, `"stack":"gdscript"`).
  String-level, hermetic stub PATH; suite stays green without Godot.
- **R11 — end-to-end, toolchain required.** `tests/e2e-gdscript.sh`: temp
  project with a minimal `project.godot` → `harness/init.sh` SHALL finish with
  the test block green, executing the real `godot --headless --path . --quit`
  smoke. Exit 2 without the toolchain; CI covers it on a `gdscript-stack` job.
  The full gdUnit4 path is verified in the first real project (alquimicat),
  not here — the vendored-addon CLI is documented, and faking it in CI would
  need the addon cloned into the fixture (non-goal, see §7).
- **R12 — docs & version.** README lists 9 stacks; the three release pins
  (`install.sh` `HARNESS_REF:-`, `package.json`, newest CHANGELOG heading)
  SHALL agree at `v0.13.0` (minor: new capability, non-breaking), tag at merge.

## 3. Requirements — cross-repo wiring

- **R13 — farga-core language.** `Language.gdscript = "gdscript"` in the
  enum (docstring already names `templates/stacks/<name>` as source of
  truth); `architect --language gdscript` validates; `farga.yaml`
  `stack.language: gdscript` round-trips through schema validation.
- **R14 — farga-core scaffold.** `STACK_MARKERS["gdscript"] =
  ("project.godot",)`; `stack_scaffold_files("gdscript", name)` SHALL write:
  a minimal but runnable `project.godot` (`config_version=5`,
  `config/name`, `config/features` "4.7",
  `run/main_scene="res://ui/main.tscn"`), a minimal `ui/main.tscn` (one root
  `Node` named `Main` — the smoke gate needs a loadable project; the user's
  stated layout names `ui/ · main.tscn` explicitly), a Godot `.gitignore`
  (`.godot/`, `*.translation`, export artifacts), six house directories with
  `.gitkeep` (`core/defs`, `app`, `data`, `locale`, `assets` — `ui/` holds
  the scene, `tests/` holds the README), and `tests/README.md` documenting
  the gdUnit4 vendoring steps and the GUT alternative. No game-specific
  files (defs, services, game logic belong to each project's spec).
  **Evidence (2026-12-08, Godot 4.7.2):** without a main scene the smoke
  errors `no main scene defined`; with the minimal scene,
  `godot --headless --path . --quit` exits 0 instantly (first-ever run
  imports caches and can take minutes — timeout is project-owned).
- **R15 — farga-core tests.** The scaffold chain
  (`new → architect --language gdscript → up`) SHALL be covered by an
  integration test asserting the full tree; existing suite stays green.
- **R16 — buildwright allowlist.** `DEFAULT_ALLOWED_COMMANDS` SHALL add:
  `godot`, `gdlint`, `gdformat`, `gdparse`, `./addons/gdUnit4/runtest.sh`
  (relative-script precedent: `./gradlew`). The default `timeout_s: 180`
  stands — the first headless import is documented as slow in
  `harness/runtime.yaml` territory (project-owned override), not widened for
  everyone.
- **R17 — farga wizard.** `LANGUAGE_OPTIONS` SHALL include `"gdscript"`
  (inserted after `android`, before `generic`, mirroring the enum); the
  language Select is data-driven and picks it up without further changes;
  the existing wizard test suite stays green.

## 4. Design decisions

- **D1 — detection marker: `project.godot` at root.** Unambiguous; collides
  with no existing marker (a Godot project with a stray `package.json` is a
  mixed repo and resolves to the higher-priority stack — accepted, same
  semantics as today).
- **D2 — two-tier TEST_CMD.** GDScript tests require a vendored addon
  (gdUnit4 lives in `addons/` of the project — there is no global test
  binary). The gate therefore degrades honestly: vendored runner when
  present, engine smoke-load otherwise. A project that does not parse its
  `project.godot` still fails the gate. This is the same philosophy as the
  audit's skip-with-reason contract.
- **D3 — chunk mirrors `go.md`.** Same six marked sections, same density
  (~40 lines), same declarative voice. Sources: official Godot style
  proposals (GDScript style guide), gdUnit4 docs, gdtoolkit defaults, and
  the house layout from draft 13 (user-provided, 2026-12-08). The maintainer
  reviews the full text at the gate.
- **D4 — gdUnit4 over GUT.** Both are documented; gdUnit4 is the reference
  (headless CLI with exit codes, active maintenance, `runtest.sh` wrapping
  the engine invocation). GUT mapping (`extends GutTest`, `gut_cmdln.gd`)
  documented in `tests/README.md` and the chunk's tests section — the
  protocol's gates are runner-agnostic by construction.
- **D5 — scaffold breadth, not depth.** `up` creates the house skeleton, the
  engine's minimum viable `project.godot` and one bare `ui/main.tscn`
  (verified: the smoke gate cannot pass without a main scene); it does NOT
  create game services, defs or more scenes (each project's spec owns those)
  and does NOT vendor gdUnit4 (that needs the editor's asset import or a git
  clone — documented in `tests/README.md`, performed once per project).
- **D6 — no local toolchain prerequisite for the unit suite.** Same contract
  as Go (R10 there): string-level tests run hermetic; only the e2e needs
  `godot` on PATH. Verified on this machine after install (Godot 4.7.2 +
  gdtoolkit 4.5.0, 2026-12-08).
- **D7 — traceability mirrors Go.** One helper `_gd_tests_define` with the
  Go shape (regex over rglob) — GDScript test functions are plain `func`
  definitions, no decorator/table indirection.
- **D8 — version 0.13.0 (minor) in harness; satellites release on their own
  cadence** (farga-core and buildwright pin nothing against harness here;
  the wizard option ships as farga's next patch).

## 5. Files touched

**harness (canonical):**

| File | Change |
|---|---|
| `templates/conventions/gdscript.md` | new — the chunk (Appendix A) |
| `init.sh` | `detect_stack()` gdscript branch; `gdscript)` case in the tooling block |
| `init-verify.sh` | gdscript branch in the gate's test-command detection (the Go lesson) |
| `templates/modules/security-audit/audit-security.sh` | `project.godot` in stack detection; `gdscript)` branch (skip-with-reason + gdlint hints) |
| `templates/modules/*/manifest.json` × 11 | add `"gdscript"` to `stacks` |
| `templates/tools/check-traceability.py` | `_gd_tests_define` + wire into `_search_tests_dir` (R9) |
| `templates/stacks/gdscript/CLAUDE.md.tpl` | new — generic base + `## Stack: GDScript (Godot 4)` |
| `tests/test-install.sh` | `test_gdscript_stack` + `test_security_audit_gdscript_stack` |
| `tests/e2e-gdscript.sh` | new — R11 smoke-level e2e (exit 2 without toolchain) |
| `.github/workflows/ci.yml` | `gdscript-stack` job; e2e in the shellcheck list |
| `README.md` · `CHANGELOG.md` · `package.json` · `install.sh` REF | 9 stacks · `v0.13.0` entry · `0.13.0` · `HARNESS_REF:-v0.13.0` + tag |

**farga-core:**

| File | Change |
|---|---|
| `src/farga_core/schema.py` | `Language.gdscript` |
| `src/farga_core/scaffold.py` | `STACK_MARKERS` + `stack_scaffold_files()` gdscript branch (R14) |
| `tests/` | scaffold-chain integration test (R15) |

**buildwright:**

| File | Change |
|---|---|
| `src/buildwright/runtime.py` | five new entries in `DEFAULT_ALLOWED_COMMANDS` (R16) |
| `tests/` | allowlist assertion update |

**farga:**

| File | Change |
|---|---|
| `src/farga/wizard.py` | `LANGUAGE_OPTIONS` + `"gdscript"` (R17) |

## 6. Tasks (batches of one dispatch each)

**Batch 1 — harness chunk + wiring**
- T1: `templates/conventions/gdscript.md` (Appendix A verbatim unless the
  gate amends it).
- T2: `init.sh` detect + tooling case; `init-verify.sh` branch;
  `tests/test-install.sh` detection test; suite green.

**Batch 2 — audit + traceability + compatibility**
- T3: `audit-security.sh` `gdscript)` branch; `"gdscript"` into the 11
  manifests; degradation test; suite green.
- T4: `check-traceability.py` `_gd_tests_define`; `CLAUDE.md.tpl`.

**Batch 3 — docs, version, e2e**
- T5: README 9 stacks, CHANGELOG v0.13.0, package.json, install.sh REF.
- T6: `tests/e2e-gdscript.sh` + ci.yml job; full suite green; local e2e
  with the installed toolchain.

**Batch 4 — satellites**
- T7: farga-core enum + scaffold + integration test; suite green.
- T8: buildwright allowlist + test; suite green.
- T9: farga `LANGUAGE_OPTIONS`; wizard tests green.

## 7. Verification

1. `bash tests/test-install.sh && bash tests/test-security.sh` — green
   without Godot (R10).
2. E2E: `bash tests/e2e-gdscript.sh` — real `godot --headless --path . --quit`
   through the copied gate (requires toolchain; covered in CI).
3. `shellcheck tests/e2e-gdscript.sh`.
4. Human eye on the generated `docs/conventions.md` — the chunk is the
   deliverable (Appendix A reviewed at this gate).
5. farga-core: full pytest suite + the new scaffold-chain test; a smoke
   `new → architect --language gdscript → up` in /tmp produces the tree and
   `godot --headless --path . --quit` passes inside it.
6. buildwright + farga suites green.
7. Merge → tag `v0.13.0`.

## 8. Non-goals

- No gdUnit4/GUT vendoring by the scaffold (D5) and no gdUnit4 CI fixture in
  harness (R11).
- No `alquimicat` project creation in this feature — the game gets its own
  concept → spec pipeline run once the stack ships.
- No export presets, no `export_presets.cfg` template.
- `scan.py`/project-scanner stays Python-only.
- No changes to `skills/` or the Anthropic PR pipeline.

## 9. Risks

- **Chunk quality is the product.** A wrong rule propagates to every Godot
  dispatch. Mitigation: sources in D3, full text reviewed at the gate,
  amendable in T1.
- **gdUnit4 CLI drift across versions.** The `-a res://tests` contract is
  pinned to the vendored addon's `runtest.sh`; if upstream changes flags, the
  fix is one line in `init.sh`'s case block (and `tests/README.md`).
- **First headless import can be slow** (importing `.godot/` cache on first
  run): gate timeout is project-owned via `harness/runtime.yaml`
  (`command_timeout_s`) — documented, not widened globally.
- **Two runners documented → dispatch ambiguity.** Mitigation: the chunk
  names gdUnit4 as the reference and GUT as the documented alternative with
  an explicit mapping; reviewers reject suites mixing both.

## Appendix A — the conventions chunk (T1 writes this verbatim)

<!-- language: GDScript (Godot 4.7+) -->
<!-- style -->
- `gdformat` non-negotiable (line length 100); `gdlint` at zero warnings —
  `# gdlint:disable` needs a why-comment.
- Static typing wherever the language allows: typed signatures (`-> void`),
  typed variables (`var coins: int = 0`), typed arrays
  (`Array[BuildingDef]`). `Variant` only at true dynamic edges (JSON, save
  files).
- Layering is the architecture: `core/` is pure `RefCounted` domain — no
  `Node`, no scene tree, deterministic; `app/` services orchestrate use
  cases; `ui/` scenes bind and render. Dependencies enter via `_init` —
  string node lookups and `@onready` stay in `ui/`, never in `core/`/`app/`.
- Prefer data over branching: defs (`core/defs/`) describe buildings, spells,
  rooms as records; scripts interpret them.
<!-- /style -->
<!-- naming -->
- Files `snake_case.gd`; classes `PascalCase`; functions and variables
  `snake_case`; constants `CONSTANT_CASE`; signals past tense
  (`coins_changed`, `spell_cast`).
- Private members `_`-prefixed; no `get_` prefix on plain property getters.
- Autoloads are named services (`SaveRepository`), never `Globals`/`Utils`;
  if it is not a service, it is not an autoload.
<!-- /naming -->
<!-- structure -->
- The house layout under `res://`: `core/` pure domain plus `core/defs/`
  data records; `app/` use-case services and ports
  (`app/save_repository.gd`); `ui/` scenes — one per room/screen;
  `data/` balance JSON; `locale/` `strings.csv`; `assets/`; `tests/`.
- `core/` imports nothing from `app/` or `ui/`; `ui/` never touches balance
  numbers — it renders what `app/` returns.
- Scene scripts are thin: bind signals to `app/` calls, no business logic
  in `_ready`/`_process`.
<!-- /structure -->
<!-- tests -->
- Tests live in `tests/` as `test_*.gd` extending `GdUnitTestSuite`
  (gdUnit4, the reference runner): `./addons/gdUnit4/runtest.sh -a
  res://tests` green headless is part of done.
- `core/` classes get scene-tree-free unit tests, table-style where inputs
  vary; scene tests only for bindings that matter. GUT is the documented
  alternative (`extends GutTest`, `gut_cmdln.gd`) — never mix runners in
  one project.
- No `print` debugging left behind; assertions come from the runner, custom
  `assert()` is not a test.
<!-- /tests -->
<!-- errors -->
- `push_error` + early return for recoverable errors; `assert()` only for
  invariants that must never ship false.
- Ignored Godot error codes are review-blocking: `if error != OK:
  push_error(...)` or handle it — never swallow silently.
- Save/load and JSON parsing validate shape at the port; a corrupted save
  fails loudly and keeps the last good save.
<!-- /errors -->
<!-- quality -->
## Code quality

- `gdlint .` empty; `gdformat --check .` clean;
  `godot --headless --path . --quit` green.
- Every user-facing string goes through `tr()` from `locale/strings.csv` —
  no hardcoded prose in scenes.
- Balance numbers live in `data/balance.json` loaded through `core/defs/` —
  never literals in scripts.
<!-- /quality -->
