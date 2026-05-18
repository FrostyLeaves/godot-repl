# Regression test for diagnostic extraction (root-cause fix).
#
# Pre-fix: `repl.eval` and `repl.validate` returned a hardcoded
# `{kind: "compile_error", message: "reload error", line: -1}` for ANY
# syntax / parser / analyzer / compile failure. Agents had no way to learn
# what was wrong, so they had to bisect their own GDScript.
#
# Root cause was NOT a Godot engine API limitation. The parser error text
# is pushed through the engine logger chain during GDScript.reload(), and
# our OutputCapture already catches it into `_last_engine_diagnostics`.
# We just weren't using it.
#
# Post-fix: compile_error.message contains the actual parser diagnostic
# text formatted as `file:line: message`, and a new `diagnostics` array
# field holds the structured entries.

extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const MethodRegistry = preload("res://../addons/godot-repl/server/method_registry.gd")
const OutputCapture = preload("res://../addons/godot-repl/evaluator/output_capture.gd")

func _init() -> void:
	TestHelper.reset()
	# OutputCapture must be installed for diagnostics to land in its buffer.
	OutputCapture.install(OutputCapture)
	test_syntax_error_carries_real_message()
	test_diagnostics_array_present()
	test_validate_also_returns_diagnostics()
	test_diagnostic_message_non_empty()
	test_diagnostic_contains_parser_text()
	test_user_line_present_and_reasonable()
	test_file_field_is_repl_synth_marker()
	OutputCapture.uninstall()
	if TestHelper.failures() > 0:
		print("FAIL: test_compile_diagnostics (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_compile_diagnostics")
	quit(0)

func _make_registry() -> MethodRegistry:
	var rpc := JSONRPC.new()
	var reg = MethodRegistry.new(rpc, "0.4.7", "editor")
	reg.register_all()
	return reg

func _call(reg: MethodRegistry, method: String, params: Dictionary, id: int = 1) -> Dictionary:
	var req := {"jsonrpc": "2.0", "method": method, "params": params, "id": id}
	var resp_str := reg.rpc.process_string(JSON.stringify(req))
	return JSON.parse_string(resp_str)

func test_syntax_error_carries_real_message() -> void:
	var reg := _make_registry()
	# Unclosed paren — parser will reject.
	var resp := _call(reg, "repl.eval", {"code": "var x = (1 +"})
	var result = resp["result"]
	TestHelper.assert_eq(result["kind"], "compile_error", "kind is compile_error")
	# Message must NOT be the hardcoded fallback.
	var msg: String = result["message"]
	TestHelper.assert_true(
		not msg.begins_with("reload error") and msg != "reload error",
		"message is real parser diagnostic, not literal 'reload error' (got: %s)" % msg
	)

func test_diagnostics_array_present() -> void:
	var reg := _make_registry()
	var resp := _call(reg, "repl.eval", {"code": "func bad: return 1"})  # malformed func decl
	var result = resp["result"]
	TestHelper.assert_eq(result["kind"], "compile_error", "kind is compile_error")
	TestHelper.assert_has_key(result, "diagnostics", "has diagnostics field")
	var diags: Array = result["diagnostics"]
	TestHelper.assert_true(diags.size() > 0, "diagnostics array non-empty (got %d)" % diags.size())
	# Each diagnostic should have at minimum file / line / message keys.
	var first: Dictionary = diags[0]
	TestHelper.assert_has_key(first, "line", "diagnostic has line")
	TestHelper.assert_has_key(first, "message", "diagnostic has message")
	TestHelper.assert_has_key(first, "file", "diagnostic has file")

func test_validate_also_returns_diagnostics() -> void:
	var reg := _make_registry()
	var resp := _call(reg, "repl.validate", {"code": "this is not gdscript"})
	var result = resp["result"]
	TestHelper.assert_eq(result["kind"], "compile_error", "validate returns compile_error")
	var msg: String = result["message"]
	TestHelper.assert_true(msg != "reload error", "validate message is real diagnostic, not fallback")

# Regression: the prior implementation passed every assertion above by
# emitting `"<file>:<line>: "` — a non-empty string with no diagnostic body
# after the colon. Assert there's actually some text past the line prefix.
func test_diagnostic_message_non_empty() -> void:
	var reg := _make_registry()
	var resp := _call(reg, "repl.eval", {"code": "var x = (1 +"})
	var msg: String = resp["result"]["message"]
	# Format is "file:line: <text>". Strip leading "file:line: " and verify
	# something remains.
	var colon_split := msg.split(": ", false, 1)
	TestHelper.assert_true(
		colon_split.size() >= 2 and colon_split[1].strip_edges() != "",
		"compile_error message must have text after 'file:line:' prefix (got: %s)" % msg
	)
	var diags: Array = resp["result"]["diagnostics"]
	TestHelper.assert_true(diags.size() > 0, "diagnostics array non-empty")
	var first: Dictionary = diags[0]
	TestHelper.assert_true(
		(first.get("message", "") as String).strip_edges() != "",
		"first diagnostic.message must be non-empty (got: %s)" % str(first)
	)

# Stronger assertion: the message should mention "Parse Error" — that's the
# literal prefix GDScript::reload uses in gdscript.cpp:824.
func test_diagnostic_contains_parser_text() -> void:
	var reg := _make_registry()
	var resp := _call(reg, "repl.eval", {"code": "var x = (1 +"})
	var msg: String = resp["result"]["message"]
	TestHelper.assert_true(
		"Parse Error" in msg or "Compile Error" in msg or "Expected" in msg,
		"compile_error message should contain parser text (got: %s)" % msg
	)

# Verify user_line is exposed and (for a single-line input) maps back to a
# sensible user-facing line number (1 or 2). The synthesized script puts the
# `extends RefCounted` + blank + func header before the body, so a body error
# in a 1-line input lands at synth line 5 → user_line 1.
func test_user_line_present_and_reasonable() -> void:
	var reg := _make_registry()
	var resp := _call(reg, "repl.eval", {"code": "var x = (1 +"})
	var result = resp["result"]
	TestHelper.assert_has_key(result, "user_line", "result has user_line")
	TestHelper.assert_has_key(result, "line", "result still has raw line")
	var diags: Array = result["diagnostics"]
	TestHelper.assert_true(diags.size() > 0, "have at least one diagnostic")
	var first: Dictionary = diags[0]
	TestHelper.assert_has_key(first, "user_line", "diagnostic has user_line")
	# `var x = (1 +` is a top-level declaration (1 decl line). Parser fails
	# inside it at user line 1 (synth line 3 = preamble +1 in decl region).
	# user_line should be 1.
	var user_line: int = int(first.get("user_line", -1))
	TestHelper.assert_true(
		user_line == 1,
		"user_line should map declaration-region error back to user line 1 (got %d, raw synth line=%d)" % [user_line, int(first.get("line", -1))]
	)

# The synthesized in-memory script has empty path; we re-label it as
# "<repl-synth>" so agents don't read empty file paths as their own file.
func test_file_field_is_repl_synth_marker() -> void:
	var reg := _make_registry()
	var resp := _call(reg, "repl.eval", {"code": "var x = (1 +"})
	var diags: Array = resp["result"]["diagnostics"]
	TestHelper.assert_true(diags.size() > 0, "have at least one diagnostic")
	var first: Dictionary = diags[0]
	var file_field: String = first.get("file", "")
	TestHelper.assert_eq(file_field, "<repl-synth>", "file field normalized to <repl-synth>")
	var msg: String = resp["result"]["message"]
	TestHelper.assert_true(
		"<repl-synth>" in msg,
		"message should include <repl-synth> marker (got: %s)" % msg
	)
