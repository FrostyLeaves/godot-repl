extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const OutputCapture = preload("res://../addons/godot-repl/evaluator/output_capture.gd")

var _captured: Array[String] = []

func _init() -> void:
	TestHelper.reset()
	OutputCapture.install()
	OutputCapture.get_instance().set_current_call("s", 1, _sink)
	print("hello world")
	push_error("intentional test error")
	OutputCapture.get_instance().clear_current_call()
	OutputCapture.uninstall()

	TestHelper.assert_true(_captured.size() >= 1, "captured at least one line")
	var has_hello := false
	for c in _captured:
		if c.contains("hello world"):
			has_hello = true
			break
	TestHelper.assert_true(has_hello, "saw hello in captured")

	var has_error := false
	for c in _captured:
		if c.contains("intentional test error") or c.contains("stderr"):
			has_error = true
			break
	TestHelper.assert_true(has_error, "captured error line")

	if TestHelper.failures() > 0:
		print("FAIL: test_output_capture (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_output_capture")
	quit(0)

func _sink(line: String, stream: String) -> void:
	_captured.append("[%s] %s" % [stream, line])
