# Regression test for v0.4.5 wrapper fail-fast.
#
# Before v0.4.5: `repl.sh -f /missing.gd` and `repl.bat -f /missing.gd` silently
# fell through to $code = null. PowerShell ConvertTo-Json serialized that as
# {"code":null}, which crashed the server's _on_eval static-type assertion
# and produced an opaque {result: null} response — impossible to debug from
# the response alone.
#
# This test invokes the appropriate wrapper for the current OS with a path
# that cannot exist, and asserts exit code 3 (endpoint/arg error). Combined
# with the server-side defensive test in test_method_registry.gd, we now
# have two layers of regression coverage for the file-not-found path.

extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")

func _init() -> void:
	TestHelper.reset()
	test_wrapper_f_nonexistent_exits_3()
	if TestHelper.failures() > 0:
		print("FAIL: test_wrapper_fail_fast (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_wrapper_fail_fast")
	quit(0)

func _addon_dir() -> String:
	# tests/project.godot makes res:// the tests/ dir; addon is at tests/../addons/godot-repl/
	var base := ProjectSettings.globalize_path("res://")
	return base.path_join("..").path_join("addons").path_join("godot-repl").simplify_path()

func test_wrapper_f_nonexistent_exits_3() -> void:
	var output: Array = []
	var exit: int
	var label: String

	if OS.get_name() == "Windows":
		# cmd /c repl.bat -f <missing>
		var bat := _addon_dir().path_join("repl.bat")
		exit = OS.execute("cmd", ["/c", bat, "-f", "C:\\__godot_repl_test_missing.gd"], output, true)
		label = "repl.bat -f nonexistent → exit 3"
	else:
		# bash repl.sh -f <missing>
		var sh := _addon_dir().path_join("repl.sh")
		exit = OS.execute(sh, ["-f", "/tmp/__godot_repl_test_missing.gd"], output, true)
		label = "repl.sh -f nonexistent → exit 3"

	TestHelper.assert_eq(exit, 3, label)
