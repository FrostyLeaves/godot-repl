extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const MethodRegistry = preload("res://../addons/godot-repl/server/method_registry.gd")
const OutputCapture = preload("res://../addons/godot-repl/evaluator/output_capture.gd")

# Verifies the v0.1.1 contract additions to repl.eval responses:
#   - result.call_id present (so repl.cancel has a usable handle)
#   - result.output present (an Array of captured print() lines)
#   - print() inside user code routes through OutputCapture into output[]
# We invoke MethodRegistry._on_eval directly. The JSONRPC.process_string
# wrapper does NOT await async callables, so we bypass it; the live TCP
# path is covered by test_jsonrpc_server_smoke.

func _init() -> void:
	TestHelper.reset()
	OutputCapture.install(OutputCapture)
	call_deferred("_start")

func _start() -> void:
	await _run()
	OutputCapture.uninstall()
	if TestHelper.failures() > 0:
		print("FAIL: test_eval_output_and_call_id (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_eval_output_and_call_id")
	quit(0)

func _run() -> void:
	var rpc := JSONRPC.new()
	var reg = MethodRegistry.new(rpc, "0.1.0", "editor")
	reg.register_all()

	# Basic eval: result must be a Dictionary with kind/value/call_id/output.
	var r1 = await reg._on_eval({"code": "1 + 2"})
	TestHelper.assert_eq(typeof(r1), TYPE_DICTIONARY, "result is Dictionary")
	TestHelper.assert_eq(r1.get("kind", ""), "value", "kind=value")
	TestHelper.assert_eq(r1.get("value", -1), 3, "value=3")
	TestHelper.assert_true(r1.has("call_id"), "result has call_id")
	TestHelper.assert_true(r1.has("output"), "result has output")
	TestHelper.assert_eq(typeof(r1.get("output")), TYPE_ARRAY, "output is Array")

	# print() inside user code lands in result.output.
	var r2 = await reg._on_eval({"code": "print(\"hello world\")\nreturn 42"})
	TestHelper.assert_eq(r2.get("value", -1), 42, "value=42")
	var captured: Array = r2.get("output", [])
	var saw_hello := false
	for entry in captured:
		if entry is Dictionary and str(entry.get("line", "")).contains("hello world"):
			saw_hello = true
			break
	TestHelper.assert_true(saw_hello, "saw 'hello world' in captured output")

	# call_id monotonically increases across calls.
	var ra = await reg._on_eval({"code": "1"})
	var rb = await reg._on_eval({"code": "2"})
	TestHelper.assert_true(rb.get("call_id", 0) > ra.get("call_id", 0), "call_id monotonic")
