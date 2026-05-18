# Regression test for v0.4.3 wrapper CRLF / em-dash bug.
#
# In v0.4.3 the Write tool produced repl.bat with LF-only line endings and
# em-dash characters in the REM banner. cmd.exe's parser desynced on those
# bytes and emitted spurious lines like
#
#   'tlocal' is not recognized as an internal or external command,
#   'M' is not recognized as an internal or external command,
#
# BEFORE printing the actual usage. The exit code was still 0 (because the
# `:help` label was reached eventually), so an exit-code-only test would
# have missed this. Fixed in v0.4.3 by writing the file with CRLF line
# endings and ASCII-only content.
#
# This test:
#   1. Invokes the wrapper with --help.
#   2. Asserts exit 0.
#   3. Asserts the combined stdout+stderr contains "Usage:" (banner printed).
#   4. Asserts the combined output does NOT contain "is not recognized"
#      (would indicate the CRLF/em-dash bug came back).

extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")

func _init() -> void:
	TestHelper.reset()
	test_wrapper_help_clean()
	if TestHelper.failures() > 0:
		print("FAIL: test_wrapper_help (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_wrapper_help")
	quit(0)

func _addon_dir() -> String:
	var base := ProjectSettings.globalize_path("res://")
	return base.path_join("..").path_join("addons").path_join("godot-repl").simplify_path()

func test_wrapper_help_clean() -> void:
	var output: Array = []
	var exit: int
	var label: String

	if OS.get_name() == "Windows":
		var bat := _addon_dir().path_join("repl.bat")
		exit = OS.execute("cmd", ["/c", bat, "--help"], output, true)
		label = "repl.bat --help"
	else:
		var sh := _addon_dir().path_join("repl.sh")
		exit = OS.execute(sh, ["--help"], output, true)
		label = "repl.sh --help"

	TestHelper.assert_eq(exit, 0, "%s exit 0" % label)

	# Combine all output lines (stdout + stderr merged when read_stderr=true).
	var combined: String = ""
	for line in output:
		combined += String(line) + "\n"

	TestHelper.assert_match(combined, "Usage:", "%s prints Usage banner" % label)
	TestHelper.assert_true(not combined.contains("is not recognized"),
		"%s no cmd parse errors" % label)
