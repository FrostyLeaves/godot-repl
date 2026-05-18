extends SceneTree

# Verify that repl.cancel actually interrupts an in-flight repl.eval, not
# just registers as a method.
# Approach:
#   - Spawn one eval that awaits a long timer (5 seconds)
#   - Don't await its response yet
#   - Send repl.cancel with the call_id we know to expect (1, since this is
#     the first eval on a fresh registry)
#   - Now await the eval's response; expect kind=cancelled, not value/timeout
#   - Verify it returned WELL before the 5-second timer would have fired

const TestHelper = preload("res://_test_helpers.gd")
const MethodRegistry = preload("res://../addons/godot-repl/server/method_registry.gd")
const OutputCapture = preload("res://../addons/godot-repl/evaluator/output_capture.gd")

func _init() -> void:
	TestHelper.reset()
	OutputCapture.install(OutputCapture)
	call_deferred("_start")

func _start() -> void:
	await _run()
	OutputCapture.uninstall()
	if TestHelper.failures() > 0:
		print("FAIL: test_cancel_effect (%d)" % TestHelper.failures())
		quit(1)
		return
	print("PASS: test_cancel_effect")
	quit(0)

func _run() -> void:
	var rpc := JSONRPC.new()
	var reg = MethodRegistry.new(rpc, "0.3.0", "editor")
	reg.register_all()

	# Fire a long-running eval. We call _on_eval indirectly via Callable —
	# direct `reg._on_eval(...)` fails to parse because GDScript sees the
	# method is a coroutine and requires `await` at the call site (which
	# would block until it finishes, defeating the test).
	var eval_code := "await Engine.get_main_loop().create_timer(5.0).timeout\nreturn 42"
	var eval_method := Callable(reg, "_on_eval")
	var t0 := Time.get_ticks_msec()
	var eval_signal = eval_method.call({"code": eval_code, "timeout_ms": 60000})

	# Give it a moment so the call_id is registered in _in_flight.
	await create_timer(0.1).timeout

	# Cancel call_id=1 (first eval on this registry).
	var cancel_method := Callable(reg, "_on_cancel")
	var cancel_resp = cancel_method.call({"id": 1})
	TestHelper.assert_eq(cancel_resp.get("kind", ""), "ok", "cancel kind=ok")
	TestHelper.assert_eq(cancel_resp.get("was_running", false), true, "cancel was_running=true")

	# Now await the (cancelled) eval to complete.
	var eval_result = await eval_signal
	var elapsed := Time.get_ticks_msec() - t0

	TestHelper.assert_eq(eval_result.get("kind", ""), "cancelled", "eval kind=cancelled after cancel")
	TestHelper.assert_true(elapsed < 2000, "eval returned in <2s (got %dms; would have been 5000ms without cancel)" % elapsed)

	# A second cancel of the same call_id now reports was_running=false.
	var resp2 = cancel_method.call({"id": 1})
	TestHelper.assert_eq(resp2.get("was_running", true), false, "stale cancel was_running=false")
