# Custom Logger that captures print()/push_error()/push_warning() calls.
#
# Routing model (v0.3+):
#   - Each in-flight eval pushes a "frame" via set_current_call(); pops it
#     via clear_current_call(). Frames stack in call order. _log_* picks the
#     TOP frame's sink — so when eval B starts while A is awaiting, B's
#     prints go to B's sink, and when A resumes, A's prints go to A's sink.
#   - When NO frame is active (engine-level errors outside any eval), the
#     message is broadcast to every registered "broadcaster" Callable. The
#     JSONRPC server registers one of these so engine warnings/errors during
#     idle time fire as repl.log notifications to all connected clients.
#
# Probe (Task 9 Step 9.0) confirmed Godot 4.6's Logger virtuals:
#   _log_message(message: String, error: bool)     — print / printerr
#   _log_error(function, file, line, code, rationale, editor_notify, error_type, backtraces)
#                                                  — push_error / push_warning
extends Logger

static var _instance: Logger
# Holds a reference to this GDScript so install() can call .new() without a
# class_name self-reference (GDScript static-scope restriction). Set by
# install(self_script) — callers preload this script and pass it in.
static var _self_script: GDScript

# Per-call frames pushed by set_current_call / popped by clear_current_call.
# Each entry: {"session": String, "call_id": int, "sink": Callable}.
var _frames: Array = []

# Broadcasters subscribed via register_broadcaster. Each is a
# Callable(method: String, params: Dictionary) the JsonrpcServer wires up
# so log lines outside any active eval still reach connected clients as
# repl.log notifications.
var _broadcasters: Array[Callable] = []

# Most recent 50 error-like lines from any source — used for debugging
# and the legacy keyword heuristic. Includes user's printerr() output.
var _last_errors: Array[String] = []
# Most recent 50 lines that came specifically through _log_error (engine
# push_error / push_warning). These are NOT user printerr calls; a non-empty
# diff during an eval reliably signals an engine-reported runtime error.
var _last_engine_errors: Array[String] = []
# Parallel structured buffer of the same events as _last_engine_errors. Each
# entry is {function: String, file: String, line: int, message: String}. Used
# by LiveSession to lift GDScript parser/compiler diagnostics out of reload()
# (which only returns Error code; the actual diagnostic text travels through
# the engine logger chain and lands here).
var _last_engine_diagnostics: Array[Dictionary] = []

# ---- Lifecycle ----

static func install(self_script: GDScript = null) -> Logger:
	if _instance != null:
		return _instance
	if self_script != null:
		_self_script = self_script
	if _self_script == null:
		_self_script = load("res://addons/godot-repl/evaluator/output_capture.gd")
	if _self_script == null:
		_self_script = load("res://../addons/godot-repl/evaluator/output_capture.gd")
	if _self_script == null:
		push_error("[godot-repl] OutputCapture.install: cannot resolve own script path")
		return null
	_instance = _self_script.new()
	OS.add_logger(_instance)
	return _instance

static func uninstall() -> void:
	if _instance != null:
		OS.remove_logger(_instance)
		_instance = null

static func get_instance() -> Logger:
	return _instance

# ---- Per-call control (called by MethodRegistry._on_eval) ----

# Push a frame for this call onto the stack.
func set_current_call(session: String, call_id: int, sink: Callable) -> void:
	_frames.append({"session": session, "call_id": call_id, "sink": sink})

# Pop THIS call's frame (matched by call_id). Safe for out-of-order completion
# — when eval A completes before eval B (both interleaved via await), A is
# removed from the middle of the stack, leaving B on top to continue
# receiving its own prints.
func clear_current_call(call_id: int = -1) -> void:
	if call_id == -1:
		# Backwards-compatible single-slot pop: remove the most recent frame.
		if not _frames.is_empty():
			_frames.pop_back()
		return
	var i := _frames.size() - 1
	while i >= 0:
		if int((_frames[i] as Dictionary).get("call_id", -1)) == call_id:
			_frames.remove_at(i)
			return
		i -= 1

func last_errors() -> Array[String]:
	return _last_errors.duplicate()

# Only the structured errors reported through _log_error (push_error /
# push_warning). LiveSession uses this for reliable runtime-error detection
# that doesn't false-positive on user's printerr("no error here") calls.
func last_engine_errors() -> Array[String]:
	return _last_engine_errors.duplicate()

# Structured siblings of last_engine_errors. Each entry has function/file/line/
# message fields. Use this when you want to filter by line number or display
# diagnostics structurally (e.g. lifting parser errors out of GDScript.reload()).
func last_engine_diagnostics() -> Array[Dictionary]:
	return _last_engine_diagnostics.duplicate(true)

# ---- Broadcasters (called by JsonrpcServer.start/stop) ----

func register_broadcaster(cb: Callable) -> void:
	if not _broadcasters.has(cb):
		_broadcasters.append(cb)

func unregister_broadcaster(cb: Callable) -> void:
	_broadcasters.erase(cb)

# ---- Logger virtual overrides ----

# Fires for print(), print_rich(), printerr() etc.
func _log_message(message: String, error: bool) -> void:
	var stream := "stderr" if error else "stdout"
	if error:
		_store_error(message)
	var sink := _top_sink()
	if sink.is_valid():
		sink.call(message, stream)
	elif error:
		# Outside any eval AND it's an error: broadcast as repl.log so agents
		# subscribing to the connection learn about engine warnings/errors.
		_broadcast_log(message, stream)

# Fires for push_error(), push_warning(), and engine ERR_FAIL macros.
#
# IMPORTANT — Godot error-chain parameter semantics (verified against
# `core/error/error_macros.cpp:109,126` and `core/core_bind.cpp:276,288`):
#   _err_print_error(function, file, line, error, message, ...)
#     → OS::print_error → LoggerBind::log_error(function, file, line, code, rationale, ...)
#     → our _log_error(...)
#
#   p_code        = the actual diagnostic text (e.g. "Parse Error: ...")
#   p_rationale   = optional second message, usually empty
#
# Earlier versions of this file mistakenly used `_p_code` (discarded) and
# stored `p_rationale` as the message — which is empty for almost every
# engine-side error. Result: GDScript reload diagnostics arrived with line
# numbers but empty message strings, masking the real parser/compiler
# output. See test_compile_diagnostics.gd for the regression test.
func _log_error(
		p_function: String, p_file: String, p_line: int,
		p_code: String, p_rationale: String,
		_p_editor_notify: bool, _p_error_type: int,
		_p_backtraces: Array) -> void:
	var diag_message: String
	if p_code != "" and p_rationale != "":
		diag_message = "%s: %s" % [p_code, p_rationale]
	elif p_code != "":
		diag_message = p_code
	else:
		diag_message = p_rationale
	var msg: String
	if diag_message != "":
		msg = "%s (%s:%d): %s" % [p_function, p_file, p_line, diag_message]
	else:
		msg = "%s (%s:%d)" % [p_function, p_file, p_line]
	_store_error(msg)
	_last_engine_errors.append(msg)
	if _last_engine_errors.size() > 50:
		_last_engine_errors.pop_front()
	_last_engine_diagnostics.append({
		"function": p_function,
		"file": p_file,
		"line": p_line,
		"message": diag_message,
	})
	if _last_engine_diagnostics.size() > 50:
		_last_engine_diagnostics.pop_front()
	var sink := _top_sink()
	if sink.is_valid():
		sink.call(msg, "stderr")
	else:
		_broadcast_log(msg, "stderr")

# ---- Private ----

func _top_sink() -> Callable:
	if _frames.is_empty():
		return Callable()
	return (_frames[_frames.size() - 1] as Dictionary).get("sink", Callable())

func _store_error(msg: String) -> void:
	_last_errors.append(msg)
	if _last_errors.size() > 50:
		_last_errors.pop_front()

func _broadcast_log(line: String, stream: String) -> void:
	if _broadcasters.is_empty():
		return
	var params := {"line": line, "stream": stream}
	for cb in _broadcasters:
		if cb.is_valid():
			cb.call("repl.log", params)
