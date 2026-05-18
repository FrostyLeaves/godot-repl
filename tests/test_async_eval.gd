extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const LiveSession = preload("res://../addons/godot-repl/evaluator/live_session.gd")
const OutputCapture = preload("res://../addons/godot-repl/evaluator/output_capture.gd")

func _init() -> void:
	TestHelper.reset()
	OutputCapture.install()
	# Defer actual execution so the engine finishes initializing the main loop
	# before user code tries to access Engine.get_main_loop().
	call_deferred("_start")

func _start() -> void:
	await _run()
	OutputCapture.uninstall()
	if TestHelper.failures() > 0:
		print("FAIL: test_async_eval (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_async_eval")
	quit(0)

func _run() -> void:
	var s := LiveSession.new("t")

	# Test 1: basic async eval — user code awaits a short timer, returns 42.
	# Use SceneTree.create_timer (via get_root().get_tree()) since
	# Engine.get_main_loop() is available once we're past _init.
	var code1 := "await Engine.get_main_loop().create_timer(0.05).timeout\nreturn 42"
	var r1 = await s.eval_async(code1, 1000)
	TestHelper.assert_eq(r1["kind"], "value", "async kind=value")
	TestHelper.assert_eq(r1["value"], 42, "async value=42")

	# Test 2: timeout — user code waits 500 ms but timeout is 50 ms.
	var code2 := "await Engine.get_main_loop().create_timer(0.5).timeout\nreturn 1"
	var r2 = await s.eval_async(code2, 50)
	TestHelper.assert_eq(r2["kind"], "timeout", "timeout kind=timeout")

	# Test 3: synchronous code (no await) still works via eval_async.
	var r3 = await s.eval_async("return 7 + 3", 1000)
	TestHelper.assert_eq(r3["kind"], "value", "sync kind=value")
	TestHelper.assert_eq(r3["value"], 10, "sync value=10")
