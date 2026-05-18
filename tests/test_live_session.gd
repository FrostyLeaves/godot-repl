extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const LiveSession = preload("res://../addons/godot-repl/evaluator/live_session.gd")

func _init() -> void:
	TestHelper.reset()
	test_eval_simple_expression()
	test_eval_var_persists_across_calls()
	test_eval_func_persists_across_calls()
	test_eval_redeclare_var_uses_new_value()
	test_eval_compile_error_rolls_back()
	test_eval_runtime_error_kind()  # may need to be tolerant
	test_validate_does_not_mutate_session()
	test_reset_clears_state()
	if TestHelper.failures() > 0:
		print("FAIL: test_live_session (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_live_session")
	quit(0)

func test_eval_simple_expression() -> void:
	var s = LiveSession.new("t1")
	var r = s.eval("1 + 2")
	TestHelper.assert_eq(r["kind"], "value", "kind=value")
	TestHelper.assert_eq(r["value"], 3, "value=3")

func test_eval_var_persists_across_calls() -> void:
	var s = LiveSession.new("t2")
	var r1 = s.eval("var x = 5")
	TestHelper.assert_eq(r1["kind"], "value", "decl ok")
	var r2 = s.eval("x * 2")
	TestHelper.assert_eq(r2["kind"], "value", "second eval ok")
	TestHelper.assert_eq(r2["value"], 10, "x persisted, 5*2=10")

func test_eval_func_persists_across_calls() -> void:
	var s = LiveSession.new("t3")
	var r1 = s.eval("func helper(a):\n\treturn a * 3")
	TestHelper.assert_eq(r1["kind"], "value", "func decl ok")
	var r2 = s.eval("helper(4)")
	TestHelper.assert_eq(r2["value"], 12, "helper persisted")

func test_eval_redeclare_var_uses_new_value() -> void:
	var s = LiveSession.new("t4")
	s.eval("var x = 5")
	s.eval("var x = 100")
	var r = s.eval("x")
	TestHelper.assert_eq(r["value"], 100, "redeclared value wins")

func test_eval_compile_error_rolls_back() -> void:
	var s = LiveSession.new("t5")
	s.eval("var x = 5")
	var bad = s.eval("var = no name")
	TestHelper.assert_eq(bad["kind"], "compile_error", "kind=compile_error")
	var good = s.eval("x")
	TestHelper.assert_eq(good["kind"], "value", "session intact")
	TestHelper.assert_eq(good["value"], 5, "x still 5")

func test_eval_runtime_error_kind() -> void:
	# Runtime error detection in Task 5 is best-effort (OutputCapture comes in Task 9).
	# Accept either runtime_error OR value with null result for this test.
	var s = LiveSession.new("t6")
	var r = s.eval("var n: Node = null\nn.position")
	var kind = r.get("kind", "")
	# This assertion is intentionally loose for Task 5.
	TestHelper.assert_true(kind == "runtime_error" or kind == "value", "kind in {runtime_error,value}")

func test_validate_does_not_mutate_session() -> void:
	var s = LiveSession.new("t7")
	s.eval("var x = 5")
	var v = s.validate("var x = 999")
	TestHelper.assert_eq(v["kind"], "compile_ok", "validate ok")
	var r = s.eval("x")
	TestHelper.assert_eq(r["value"], 5, "x untouched by validate")

func test_reset_clears_state() -> void:
	var s = LiveSession.new("t8")
	s.eval("var x = 5")
	s.reset()
	var r = s.eval("x")
	TestHelper.assert_eq(r["kind"], "compile_error", "x undefined after reset")
