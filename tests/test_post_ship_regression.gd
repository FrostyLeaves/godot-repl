extends SceneTree

# Regression tests for bugs that escaped to production in v0.1.0 and were
# fixed in v0.1.1. Each is small and standalone; they guard the specific
# code paths so the bugs cannot quietly come back.

const TestHelper = preload("res://_test_helpers.gd")
const OutputCapture = preload("res://../addons/godot-repl/evaluator/output_capture.gd")
const JsonrpcServer = preload("res://../addons/godot-repl/server/jsonrpc_server.gd")

func _init() -> void:
	TestHelper.reset()
	call_deferred("_start")

func _start() -> void:
	await _run()
	if TestHelper.failures() > 0:
		print("FAIL: test_post_ship_regression (%d)" % TestHelper.failures())
		quit(1)
		return
	print("PASS: test_post_ship_regression")
	quit(0)

func _run() -> void:
	# ── Bug 1 ───────────────────────────────────────────────────────────
	# v0.1.0: OutputCapture._static_init called load() of its own script
	# during script init, which returned null (circular). install() then
	# crashed on _self_script.new() with "Cannot call method 'new' on a
	# null value". Fix in v0.1.1: install(self_script=null) accepts the
	# caller's preload reference and falls back to runtime load.
	# Verify both paths.

	# Path 1: caller passes the script (production path from plugin.gd).
	var inst1 := OutputCapture.install(OutputCapture)
	TestHelper.assert_true(inst1 != null, "install(self_script) returns non-null")
	OutputCapture.uninstall()

	# Path 2: caller omits the script (fallback runtime-load path).
	# At this point the script has been fully loaded (we're past static
	# init), so load() of its own path succeeds.
	var inst2 := OutputCapture.install()
	TestHelper.assert_true(inst2 != null, "install() no-arg returns non-null (fallback load worked)")
	# Idempotent: second install returns the same instance, doesn't double-add.
	var inst3 := OutputCapture.install()
	TestHelper.assert_eq(inst3, inst2, "install() is idempotent (same instance)")
	OutputCapture.uninstall()

	# ── Bug 2 ───────────────────────────────────────────────────────────
	# v0.1.0: JsonrpcServer._dispatch_async did
	#   var r = callable.call(params); if r is Signal: r = await r
	# In Godot 4.6 this raises "Trying to call an async function without
	# await" at the call site itself — the engine detects the callable's
	# underlying function is async and requires await directly on the
	# call. Fix in v0.1.1: `var r = await callable.call(params)`.
	#
	# We exercise the path by spinning up a real JsonrpcServer instance —
	# if the regression returned, just constructing+starting would not
	# fail, but the first repl.eval through it would. Rather than redo
	# the full TCP path (test_jsonrpc_server_smoke does that), assert
	# that `await callable.call(...)` on an async method returns a
	# Dictionary directly (not a Signal), which is the post-fix contract.
	OutputCapture.install(OutputCapture)
	var rpc := JSONRPC.new()
	var reg_class = load("res://../addons/godot-repl/server/method_registry.gd")
	var reg = reg_class.new(rpc, "0.3.0", "editor")
	reg.register_all()
	var eval_cb := Callable(reg, "_on_eval")
	# await directly on the call expression — this is the contract.
	var r = await eval_cb.call({"code": "1 + 1"})
	TestHelper.assert_eq(typeof(r), TYPE_DICTIONARY, "await callable.call returns Dictionary (not raw Signal)")
	TestHelper.assert_eq(r.get("kind", ""), "value", "result kind=value")
	TestHelper.assert_eq(r.get("value", -1), 2, "result value=2")
	OutputCapture.uninstall()

	# ── Bug 3 ───────────────────────────────────────────────────────────
	# v0.2.2 found via integration test: _build_effective_body left
	# `func _eval_N() -> Variant:` with a body whose last line was an
	# assignment (no return). GDScript's analyzer rejects with "Not all
	# code paths return a value", every reload fails, session source rolls
	# back, var mutation never lands.
	#
	# Cover: a body that ends in a compound assignment must compile and
	# the assignment must take effect.
	OutputCapture.install(OutputCapture)
	var ls_class = load("res://../addons/godot-repl/evaluator/live_session.gd")
	var s = ls_class.new("regression")
	var r1 = await s.eval_async("var n = 10")
	TestHelper.assert_eq(r1.get("kind", ""), "value", "var n = 10 compiles")
	var r2 = await s.eval_async("n += 5")
	TestHelper.assert_eq(r2.get("kind", ""), "value", "n += 5 compiles (no 'all paths return' error)")
	var r3 = await s.eval_async("n")
	TestHelper.assert_eq(r3.get("value", -1), 15, "n mutated from 10 to 15 (assignment persisted)")
	OutputCapture.uninstall()
