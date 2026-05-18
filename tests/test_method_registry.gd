extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const MethodRegistry = preload("res://../addons/godot-repl/server/method_registry.gd")

func _init() -> void:
	TestHelper.reset()
	test_repl_eval_via_jsonrpc()
	test_repl_validate_via_jsonrpc()
	test_repl_reset_via_jsonrpc()
	test_repl_list_sessions_via_jsonrpc()
	test_repl_info_via_jsonrpc()
	test_unknown_method_returns_rpc_error()
	test_eval_with_null_code_returns_compile_error()
	test_eval_with_non_string_code_returns_compile_error()
	if TestHelper.failures() > 0:
		print("FAIL: test_method_registry (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_method_registry")
	quit(0)

func _make_registry() -> MethodRegistry:
	var rpc := JSONRPC.new()
	var reg = MethodRegistry.new(rpc, "0.1.0", "editor")
	reg.register_all()
	return reg

func _call(reg: MethodRegistry, method: String, params: Dictionary, id: int = 1) -> Dictionary:
	var req := {"jsonrpc": "2.0", "method": method, "params": params, "id": id}
	var resp_str := reg.rpc.process_string(JSON.stringify(req))
	return JSON.parse_string(resp_str)

func test_repl_eval_via_jsonrpc() -> void:
	var reg := _make_registry()
	var resp := _call(reg, "repl.eval", {"code": "1 + 2"})
	TestHelper.assert_eq(resp["id"], 1, "id echoed")
	var result = resp["result"]
	TestHelper.assert_eq(result["kind"], "value", "kind=value")
	TestHelper.assert_eq(result["value"], 3, "value=3")

func test_repl_validate_via_jsonrpc() -> void:
	var reg := _make_registry()
	var resp := _call(reg, "repl.validate", {"code": "1 + 2"})
	TestHelper.assert_eq(resp["result"]["kind"], "compile_ok", "validates")

func test_repl_reset_via_jsonrpc() -> void:
	var reg := _make_registry()
	_call(reg, "repl.eval", {"code": "var x = 5"})
	var r := _call(reg, "repl.reset", {})
	TestHelper.assert_eq(r["result"]["kind"], "ok", "reset ok")
	var r2 := _call(reg, "repl.eval", {"code": "x"})
	TestHelper.assert_eq(r2["result"]["kind"], "compile_error", "x gone")

func test_repl_list_sessions_via_jsonrpc() -> void:
	var reg := _make_registry()
	_call(reg, "repl.eval", {"code": "1", "session": "s1"})
	_call(reg, "repl.eval", {"code": "2", "session": "s2"})
	var r := _call(reg, "repl.list_sessions", {})
	TestHelper.assert_eq(r["result"]["sessions"].size(), 2, "two sessions")

func test_repl_info_via_jsonrpc() -> void:
	var reg := _make_registry()
	var r := _call(reg, "repl.info", {})
	TestHelper.assert_eq(r["result"]["target"], "editor", "target=editor")
	TestHelper.assert_has_key(r["result"], "godot_version", "has version")

func test_unknown_method_returns_rpc_error() -> void:
	var reg := _make_registry()
	var resp := _call(reg, "repl.nonexistent", {})
	TestHelper.assert_has_key(resp, "error", "has rpc error")

# Regression: wrapper -f path used to silently send {"code":null} when the
# file didn't resolve, crashing _on_eval's static-type assertion and returning
# {result:null} with no kind. Now we return a clean compile_error instead.
func test_eval_with_null_code_returns_compile_error() -> void:
	var reg := _make_registry()
	var resp := _call(reg, "repl.eval", {"code": null})
	TestHelper.assert_eq(resp["id"], 1, "id echoed for null code")
	TestHelper.assert_has_key(resp, "result", "has result (not error)")
	var result = resp["result"]
	TestHelper.assert_eq(result["kind"], "compile_error", "null code → compile_error")
	TestHelper.assert_true(
		(result["message"] as String).contains("must be a String"),
		"message explains type problem"
	)

func test_eval_with_non_string_code_returns_compile_error() -> void:
	var reg := _make_registry()
	# Integer code value — should also be rejected cleanly.
	var resp := _call(reg, "repl.eval", {"code": 42})
	var result = resp["result"]
	TestHelper.assert_eq(result["kind"], "compile_error", "int code → compile_error")
	# Dictionary code value.
	var resp2 := _call(reg, "repl.eval", {"code": {"oops": 1}})
	TestHelper.assert_eq(resp2["result"]["kind"], "compile_error", "dict code → compile_error")
