# Contributing to godot-repl

Thanks for looking. This document covers running the test suite and the project's design philosophy.

## Running the test suite

Tests are headless GDScript. They require a Godot 4.x binary — **do not assume `godot` is on `PATH`**:

```bash
export GODOT="/path/to/godot.exe"   # whatever your install is called
for t in tests/test_*.gd; do
  name=$(basename "$t" .gd)
  "$GODOT" --headless --path tests/ --script "res://$name.gd"
done
```

Each test prints `PASS: <name>` and exits 0 on success, or `FAIL: <name>` and exits non-zero on failure. The full suite takes ~30 seconds.

A test file is `extends SceneTree`. Async tests use the `call_deferred("_start")` trick so the main loop is initialized before `await` calls fire.

## Adding a test

Create `tests/test_<thing>.gd`:

```gdscript
extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const Thing = preload("res://../addons/godot-repl/path/to/thing.gd")

func _init() -> void:
    TestHelper.reset()
    test_case_a()
    test_case_b()
    if TestHelper.failures() > 0:
        print("FAIL: test_<thing> (%d)" % TestHelper.failures())
        quit(1)
    print("PASS: test_<thing>")
    quit(0)

func test_case_a() -> void:
    TestHelper.assert_eq(1 + 1, 2, "trivial math")
```

For async / SceneTree-dependent code, use `call_deferred("_start")` from `_init` and put the work in `_start` — see `tests/test_eval_output_and_call_id.gd`.

## Design philosophy

godot-repl is the smallest viable implementation of the thesis: "the future of AI agent infrastructure is direct evaluation of the host language, not predefined tools." Concretely:

- The public surface is the JSONRPC schema. Keep it small. New methods need a justification beyond "an agent could call this directly via `repl.eval` instead."
- Extensions go through `AbilityRegistry`, not new core methods. If you find yourself wanting to add `repl.do_X`, write `godot-agent-X` instead.
- We lean on engine APIs (`JSONRPC`, `TCPServer`, `Logger`, `GDScript.set_source_code` / `reload`) rather than reinventing parallel scaffolding.
- Tests are first-class. Every code path that has bitten us in production gets a regression test.

## Versioning

[SemVer](https://semver.org/) at the JSONRPC surface:

- **MAJOR** — incompatible schema changes (rename method, remove field, change semantics).
- **MINOR** — backwards-compatible additions (new method, new optional param, new response field).
- **PATCH** — bug fixes, internal refactors, doc-only changes.

The `version` field in `addons/godot-repl/plugin.cfg` and `ADDON_VERSION` in `addons/godot-repl/plugin.gd` must agree. Bump in the same commit.

## License

Contributions are under [MIT](LICENSE). By submitting a patch you agree to license it that way.
