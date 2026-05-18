# Long-lived (GDScript, Object) pair. Each eval:
#   1. Classify code into declarations (A) and body (B).
#   2. Apply last-line auto-return heuristic to B.
#   3. Merge A into accumulator (replace by name).
#   4. Assemble source; reload(true). On failure: rollback, return compile_error.
#   5. Call _eval_N(); serialize result.
#
# Async/cancel/timeout/OutputCapture added in Task 9.
extends RefCounted
class_name GodotReplLiveSession

const SourceBuilder = preload("source_builder.gd")
const ResultSerializer = preload("result_serializer.gd")
const RaceHelper = preload("../server/race_helper.gd")
const OutputCapture = preload("output_capture.gd")

signal _cancel_requested

var session_id: String
var _script: GDScript
var _instance: Object
var _declarations_by_name: Dictionary = {}  # name → block text
var _ordered_decl_keys: Array[String] = []  # insertion-order names
var _eval_counter: int = 0
var _last_good_source: String = ""
# Last user-provided code (set on every eval/validate before reload). Used by
# `_diagnostic_hint` to suggest fixes that depend on what the user wrote
# (e.g. `;` separator detection).
var _last_user_code: String = ""
var _decl_name_re: RegEx
var _var_init_re: RegEx

func _init(p_session_id: String) -> void:
	session_id = p_session_id
	_decl_name_re = RegEx.new()
	_decl_name_re.compile("^(?:var|const|func|class|signal|enum|static)\\s+([a-zA-Z_][a-zA-Z0-9_]*)")
	_var_init_re = RegEx.new()
	_var_init_re.compile("^var\\s+([a-zA-Z_][a-zA-Z0-9_]*)\\s*(?::\\s*[^=]+)?\\s*(?::=|=)\\s*(.+)$")
	_script = GDScript.new()
	_script.source_code = "extends RefCounted\n"
	if _script.reload(false) != OK:
		push_error("[godot-repl] LiveSession init: initial reload failed")
	_instance = _script.new()
	_last_good_source = _script.source_code

func declaration_count() -> int:
	return _ordered_decl_keys.size()

# ---- Cross-restart persistence ----
#
# The persisted state is a Dictionary with three fields:
#   {
#     "source":              <full _script.source_code as String>,
#     "declarations_by_name": <Dictionary mapping name → decl block text>,
#     "ordered_decl_keys":   <Array of names in registration order>,
#   }
# It is JSON-serializable. On restore we re-set the source, reload(false),
# and instantiate — so `var x = INITIAL` re-runs the initial expression.
# Pure values (int, string, dict-of-values, ...) recover perfectly; Object
# references whose `INITIAL` depends on a now-stale runtime context (a Node
# from the previous session, etc.) will fail or produce different values.
# This is a documented limitation: durable agent code goes into project
# files, not session state.

func save_state() -> Dictionary:
	return {
		"source": _script.source_code,
		"declarations_by_name": _declarations_by_name.duplicate(true),
		"ordered_decl_keys": Array(_ordered_decl_keys),
	}

func restore_state(state: Dictionary) -> bool:
	# Verify shape first; refuse rather than half-restore on garbage input.
	if not (state.has("source") and state.has("declarations_by_name") and state.has("ordered_decl_keys")):
		push_warning("[godot-repl] LiveSession.restore_state: missing fields")
		return false
	var source: String = state["source"]
	var decls: Dictionary = state["declarations_by_name"]
	var keys_raw: Array = state["ordered_decl_keys"]
	_instance = null  # release reference so reload(false) is allowed
	_script.source_code = source
	if _script.reload(false) != OK:
		push_warning("[godot-repl] LiveSession.restore_state: reload failed; aborting restore")
		# Reset to empty.
		_script.source_code = "extends RefCounted\n"
		_script.reload(false)
		_instance = _script.new()
		_declarations_by_name = {}
		_ordered_decl_keys = []
		_last_good_source = _script.source_code
		return false
	_instance = _script.new()
	_last_good_source = source
	_declarations_by_name = decls.duplicate(true)
	_ordered_decl_keys = []
	for k in keys_raw:
		_ordered_decl_keys.append(String(k))
	_eval_counter = 0
	return true

func eval(code: String) -> Dictionary:
	_last_user_code = code
	var t0 := Time.get_ticks_usec()
	var cls := SourceBuilder.classify(code)
	var named := PackedStringArray()
	var unnamed := PackedStringArray()
	_split_named_unnamed(cls.declarations, named, unnamed)

	# Snapshot for rollback.
	var prev_keys := _ordered_decl_keys.duplicate()
	var prev_vals := _declarations_by_name.duplicate()
	_merge_declarations(named)

	# Body = [prefix assignments] + [unnamed bad decls] + [user body with auto-return].
	var body := _build_effective_body(_build_var_init_prefix(named), unnamed, cls.body)

	_eval_counter += 1
	var method := "_eval_%d" % _eval_counter
	var source := SourceBuilder.assemble(_flatten_declarations(), body, method)
	var prev_source := _script.source_code

	# Snapshot the engine-diagnostic buffer BEFORE reload. GDScript.reload()
	# only returns Error code, but the parser / analyzer / compiler push their
	# real diagnostics (line, message) through the engine logger chain — which
	# our OutputCapture catches. Any new entries appearing in the buffer
	# during reload() are the actual error text we want to return to the agent.
	var diag_snapshot := _diagnostic_snapshot()

	_script.source_code = source
	if _script.reload(true) != OK:
		var diags := _diagnostics_since(diag_snapshot)
		_ordered_decl_keys = prev_keys
		_declarations_by_name = prev_vals
		_eval_counter -= 1
		_script.source_code = prev_source
		_script.reload(true)
		return _build_compile_error(diags)
	_last_good_source = source

	if not _instance.has_method(method):
		return {"kind": "compile_error", "message": "method %s missing" % method, "line": -1}

	# Runtime errors print to stderr but aren't catchable until Task 9 OutputCapture.
	var result = _instance.call(method)
	var took_ms := (Time.get_ticks_usec() - t0) / 1000
	return {
		"kind": "value",
		"value": ResultSerializer.serialize(result),
		"value_type": ResultSerializer.value_type(result),
		"value_repr": ResultSerializer.value_repr(result),
		"took_ms": took_ms,
	}

func request_cancel() -> void:
	_cancel_requested.emit()

func eval_async(code: String, timeout_ms: int = 60000, serialize_opts: Dictionary = {}) -> Dictionary:
	_last_user_code = code
	var t0 := Time.get_ticks_usec()
	var cls := SourceBuilder.classify(code)
	var named := PackedStringArray()
	var unnamed := PackedStringArray()
	_split_named_unnamed(cls.declarations, named, unnamed)

	# Snapshot for rollback.
	var prev_keys := _ordered_decl_keys.duplicate()
	var prev_vals := _declarations_by_name.duplicate()
	_merge_declarations(named)

	# Body = [prefix assignments] + [unnamed bad decls] + [user body with auto-return].
	var body := _build_effective_body(_build_var_init_prefix(named), unnamed, cls.body)

	_eval_counter += 1
	var method := "_eval_%d" % _eval_counter
	var source := SourceBuilder.assemble(_flatten_declarations(), body, method)
	var prev_source := _script.source_code

	var capture: Object = OutputCapture.get_instance()

	# See eval() — same diagnostic-extraction trick. We snapshot the engine
	# diagnostic buffer before reload, and on failure read the diff to get
	# the parser/compiler error text that the public reload() API hides.
	var diag_snapshot := _diagnostic_snapshot()

	_script.source_code = source
	if _script.reload(true) != OK:
		var diags := _diagnostics_since(diag_snapshot)
		_ordered_decl_keys = prev_keys
		_declarations_by_name = prev_vals
		_eval_counter -= 1
		_script.source_code = prev_source
		_script.reload(true)
		return _build_compile_error(diags)
	_last_good_source = source

	if not _instance.has_method(method):
		return {"kind": "compile_error", "message": "method %s missing" % method, "line": -1}

	# Snapshot engine-error baseline AFTER reload — reload itself may push
	# errors when previously-orphaned coroutines (from earlier timeouts/cancels)
	# discover their function code has been replaced. Those don't belong to
	# this call. We watch _log_error (push_error/push_warning) only, so user
	# printerr() calls also don't false-trigger runtime_error.
	var err_baseline: int = 0
	if capture != null:
		err_baseline = (capture.last_engine_errors() as Array).size()

	# --- Async-safe call via _AsyncRunner ---
	# In Godot 4.6, calling an async function via .call() without await causes
	# an error. We use _AsyncRunner (a Node with a tree) to await the call and
	# emit done(result) so we can race against timeout/cancel.
	#
	# Fallback: if no SceneTree is available (e.g. during engine startup or unit
	# tests that call eval_async synchronously), run the method directly. This
	# gives no timeout/cancel support but keeps the API consistent.
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var result: Variant
	if tree == null:
		# Sync fallback: no tree available for timers/await.
		result = _instance.call(method)
	else:
		var runner := _AsyncRunner.new()
		tree.root.add_child(runner)

		var timeout_emitter := _TimeoutEmitter.new()
		tree.root.add_child(timeout_emitter)
		# timeout_ms <= 0 means "no timeout" — skip start(), the `fired` signal
		# stays silent forever and the race resolves on result-or-cancel only.
		if timeout_ms > 0:
			timeout_emitter.start(timeout_ms)

		var combiner := _SignalCombiner.new()
		tree.root.add_child(combiner)
		combiner.bind(timeout_emitter.fired, _cancel_requested)

		# IMPORTANT: start the runner AFTER setting up the race so we don't miss
		# an immediate (sync) result firing before race() connects to runner.done.
		# call_deferred ensures runner.run() executes on the next frame, after the
		# current call stack unwinds and the race awaiter is connected.
		runner.run.call_deferred(_instance, method)

		# Race: eval result vs (timeout or cancel).
		var race_res: Array = await RaceHelper.race(runner.done, combiner.fired)

		# Cleanup.
		runner.queue_free()
		combiner.queue_free()
		timeout_emitter.queue_free()

		if race_res[0] == "b":
			# Combiner fired first — was it timeout or cancel?
			if combiner.last_source == "timeout":
				return {"kind": "timeout", "timeout_ms": timeout_ms}
			else:
				return {"kind": "cancelled"}
		else:
			result = race_res[1]

	# Check for engine-reported runtime errors during this eval. We watch
	# last_engine_errors (push_error / push_warning) — NOT last_errors,
	# which would also fire for user printerr() calls.
	if capture != null:
		var cur_engine: Array = capture.last_engine_errors() as Array
		if cur_engine.size() > err_baseline:
			var new_errs: Array = cur_engine.slice(err_baseline)
			var combined := "\n".join(PackedStringArray(new_errs))
			return {"kind": "runtime_error", "message": combined, "stack": []}

	var took_ms := (Time.get_ticks_usec() - t0) / 1000
	return {
		"kind": "value",
		"value": ResultSerializer.serialize(result, serialize_opts),
		"value_type": ResultSerializer.value_type(result),
		"value_repr": ResultSerializer.value_repr(result),
		"took_ms": took_ms,
	}

func validate(code: String) -> Dictionary:
	_last_user_code = code
	var cls := SourceBuilder.classify(code)
	var named := PackedStringArray()
	var unnamed := PackedStringArray()
	_split_named_unnamed(cls.declarations, named, unnamed)
	# Merge new named decls into scratch copy to avoid duplicate-name errors.
	var scratch_decls := _merge_into_copy(named)
	var body := _build_effective_body(PackedStringArray(), unnamed, cls.body)
	var scratch := GDScript.new()
	scratch.source_code = SourceBuilder.assemble(scratch_decls, body, "_eval_validate")
	var diag_snapshot := _diagnostic_snapshot()
	if scratch.reload(false) != OK:
		var diags := _diagnostics_since(diag_snapshot)
		return _build_compile_error(diags)
	return {"kind": "compile_ok"}

func reset() -> void:
	_declarations_by_name.clear()
	_ordered_decl_keys.clear()
	_eval_counter = 0
	_instance = null  # Free instance before reload(false) — engine requires it.
	_script.source_code = "extends RefCounted\n"
	_script.reload(false)
	_instance = _script.new()
	_last_good_source = _script.source_code

# --- Diagnostic extraction helpers ---
#
# GDScript.reload() returns Error code only; the public API does not expose the
# parser / analyzer / compiler diagnostic text. But that text travels through
# the engine logger chain (via _err_print_error in gdscript.cpp), which our
# OutputCapture catches and structures in _last_engine_diagnostics. So we can
# extract the actual error by snapshotting the buffer before reload, then
# slicing entries added during reload on failure.

func _diagnostic_snapshot() -> int:
	var capture: Object = OutputCapture.get_instance()
	if capture == null:
		return 0
	return (capture.last_engine_diagnostics() as Array).size()

func _diagnostics_since(snapshot: int) -> Array:
	var capture: Object = OutputCapture.get_instance()
	if capture == null:
		return []
	var all_diags: Array = capture.last_engine_diagnostics()
	if snapshot >= all_diags.size():
		return []
	return all_diags.slice(snapshot)

func _build_compile_error(diagnostics: Array) -> Dictionary:
	if diagnostics.is_empty():
		# Fall back to the historical message if reload failed but we caught
		# nothing — this would be unusual (reload should always log on failure)
		# but matches the pre-diagnostics behavior.
		return {"kind": "compile_error", "message": "reload error", "line": -1, "user_line": -1, "diagnostics": []}
	# Enrich each diagnostic with a `user_line` mapped back from the
	# synthesized-script line number, and normalize the `file` field so
	# agents don't read empty strings as their own file's path.
	var decl_line_count := _flatten_declarations().size()
	var enriched: Array = []
	for d in diagnostics:
		var dl: Dictionary = (d as Dictionary).duplicate()
		var synth_line: int = int(dl.get("line", -1))
		dl["user_line"] = SourceBuilder.map_synth_line_to_user_line(synth_line, decl_line_count)
		var file_field: String = dl.get("file", "")
		if file_field == "" or file_field == "built-in":
			dl["file"] = "<repl-synth>"
		enriched.append(dl)
	var first: Dictionary = enriched[0]
	var lines: Array = []
	for d in enriched:
		var dl: Dictionary = d
		var ul: int = int(dl.get("user_line", -1))
		var line_text := "line %d" % ul if ul > 0 else "synth-line %d" % int(dl.get("line", -1))
		lines.append("%s (%s): %s" % [dl.get("file", "<unknown>"), line_text, dl.get("message", "")])
	var msg := "\n".join(PackedStringArray(lines))
	# Append targeted hints for parser errors whose root cause is almost always
	# Tab/space mixing or other REPL-synthesis quirks — these are confusing in
	# REPL workflows because the symptom (e.g. "Expected expression as dict key")
	# bears no obvious relationship to the cause (indentation).
	var hint := _diagnostic_hint(msg, _flatten_declarations(), _last_user_code)
	if hint != "":
		msg += "\n\nHint: " + hint
	return {
		"kind": "compile_error",
		"message": msg,
		"line": first.get("line", -1),
		"user_line": first.get("user_line", -1),
		"diagnostics": enriched,
	}

# Heuristic hints. Conservative — only fire when the parser text is one we've
# repeatedly seen tied to a specific REPL-side cause.
static func _diagnostic_hint(message: String, _decls: PackedStringArray, user_code: String) -> String:
	if "Expected expression as dictionary key" in message:
		return "this parser error almost always means a multi-line `Dictionary` literal in your input has mixed tabs and 4-space indentation. The REPL evaluator synthesizes a tab-indented wrapper, so continuation lines of dict/array literals must also use TABs. Fix: convert leading whitespace in your file to tabs, OR rewrite as imperative `var d := {}; d[\"k\"] = v` statements. See references/recipes.md → \"Indentation rule\"."
	if "Expected indented block after lambda declaration" in message:
		return "GDScript lambdas (`var f = func(): ...`) require the body on the same line as the `func()` keyword OR a single indented expression. Multi-line bodies are NOT supported. For multi-statement helper functions in REPL, use a top-level named function instead: `func _helper(): ...\\nreturn _helper()`. See references/recipes.md → \"Pack-and-save\" for the pattern."
	if "Used spaces, expected tabs for indentation" in message or "Used tabs, expected spaces for indentation" in message:
		return "your input mixes tabs and spaces for indentation. The REPL synthesizes a tab-indented wrapper, so your input must use TABs throughout. See references/recipes.md → \"Indentation rule\"."
	# `;` as statement separator is a common reflex from JS/Python/C — GDScript
	# rejects it. Symptoms observed in REPL:
	#   - "Expected new line after ..." (when the next token would be valid at
	#     statement boundary but parser was mid-statement)
	#   - "Unexpected ... in class body" (when classify() routed the line to the
	#     declarations region — `var x = expr; return y` ends up emitting a
	#     `return` at class scope, which is invalid)
	if ";" in user_code:
		var semicolon_symptom := ("Expected new line" in message
			or "Expected newline" in message
			or ("Unexpected" in message and "in class body" in message))
		if semicolon_symptom:
			return "GDScript does NOT support `;` as a statement separator — each statement must be on its own line. Either rewrite as multi-line input (use `repl.bat -f` with a file, or stdin `<<EOF`), or remove the `;`."
	return ""

# --- Private helpers ---

func _build_effective_body(prefix: PackedStringArray, unnamed: PackedStringArray, raw_body: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	for line in prefix:
		out.append(line)
	for line in unnamed:
		out.append(line)
	var auto := SourceBuilder.apply_auto_return(raw_body)
	for line in auto:
		out.append(line)
	# `_eval_N() -> Variant` must have a return on every path or GDScript
	# refuses to compile with "Not all code paths return a value". If the
	# last substantive line is already a `return ...` (because auto-return
	# wrapped it, or the user wrote one) we'd produce unreachable code by
	# appending another — accept that as a warning rather than risk the
	# compile error. Detect the case where we need a fallback: empty body,
	# or last non-comment / non-empty line is not `return` and not a control
	# flow that always returns.
	if not _ends_with_return(out):
		out.append("return null")
	return out

static func _ends_with_return(lines: PackedStringArray) -> bool:
	var i := lines.size() - 1
	while i >= 0:
		var stripped: String = lines[i].strip_edges()
		if stripped == "" or stripped.begins_with("#"):
			i -= 1
			continue
		return stripped.begins_with("return")
	return false

func _split_named_unnamed(decls: PackedStringArray, named: PackedStringArray, unnamed: PackedStringArray) -> void:
	for block in _group_decl_blocks(decls):
		var target := named if _decl_block_name(block) != "" else unnamed
		for line in block.split("\n"):
			target.append(line)

func _merge_declarations(new_decls: PackedStringArray) -> void:
	for block in _group_decl_blocks(new_decls):
		var name := _decl_block_name(block)
		if name == "":
			continue
		if not _declarations_by_name.has(name):
			_ordered_decl_keys.append(name)
		_declarations_by_name[name] = block

func _merge_into_copy(new_decls: PackedStringArray) -> PackedStringArray:
	var by_name: Dictionary = _declarations_by_name.duplicate()
	var keys: Array[String] = _ordered_decl_keys.duplicate()
	for block in _group_decl_blocks(new_decls):
		var name := _decl_block_name(block)
		if name == "":
			continue
		if not by_name.has(name):
			keys.append(name)
		by_name[name] = block
	var out := PackedStringArray()
	for key in keys:
		for line in (by_name[key] as String).split("\n"):
			out.append(line)
	return out

func _group_decl_blocks(lines: PackedStringArray) -> Array:
	var blocks: Array = []
	var current := ""
	for line in lines:
		if line.length() > 0 and line[0] != "\t" and line[0] != " ":
			if current != "":
				blocks.append(current)
			current = line
		else:
			if current != "":
				current += "\n" + line
	if current != "":
		blocks.append(current)
	return blocks

func _decl_block_name(block: String) -> String:
	var m := _decl_name_re.search(block.split("\n")[0])
	return m.get_string(1) if m else ""

func _flatten_declarations() -> PackedStringArray:
	var out := PackedStringArray()
	for name in _ordered_decl_keys:
		for line in (_declarations_by_name[name] as String).split("\n"):
			out.append(line)
	return out

func _build_var_init_prefix(named_decls: PackedStringArray) -> PackedStringArray:
	# Re-assign var initializer values in the body so user's new value wins
	# over the hot-reload state migration of the previous value.
	var prefix := PackedStringArray()
	for line in named_decls:
		if line.length() == 0 or line[0] == "\t" or line[0] == " ":
			continue
		var m := _var_init_re.search(line)
		if m:
			prefix.append(m.get_string(1) + " = " + m.get_string(2))
	return prefix

# ---- Inner classes for async eval ----

# Runs an async (or sync) call in a Node context so timers work, and emits
# done(result) when the call completes. Must be added to the scene tree first.
class _AsyncRunner extends Node:
	signal done(result)
	func run(inst: Object, method: StringName) -> void:
		var result = await inst.call(method)
		done.emit(result)

# Emits `fired` after a given number of milliseconds.
class _TimeoutEmitter extends Node:
	signal fired
	func start(ms: int) -> void:
		await get_tree().create_timer(ms / 1000.0).timeout
		fired.emit()

# Aggregates two signals into a single `fired` signal (first one wins).
# Records which source fired in `last_source`.
class _SignalCombiner extends Node:
	signal fired
	var last_source: String = ""

	func bind(sig_timeout: Signal, sig_cancel: Signal) -> void:
		sig_timeout.connect(_on_timeout, CONNECT_ONE_SHOT)
		sig_cancel.connect(_on_cancel, CONNECT_ONE_SHOT)

	func _on_timeout() -> void:
		if last_source != "":
			return  # already fired
		last_source = "timeout"
		fired.emit()

	func _on_cancel() -> void:
		if last_source != "":
			return  # already fired
		last_source = "cancel"
		fired.emit()
