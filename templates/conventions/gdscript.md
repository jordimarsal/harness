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
