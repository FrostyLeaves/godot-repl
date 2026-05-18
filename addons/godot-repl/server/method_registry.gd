# Registers `repl.*` methods on a JSONRPC instance. Maintains the session
# pool and dispatches to LiveSession.
extends RefCounted
class_name GodotReplMethodRegistry

const LiveSession = preload("../evaluator/live_session.gd")
const OutputCapture = preload("../evaluator/output_capture.gd")
const AbilityRegistry = preload("../ability_registry.gd")

var rpc: JSONRPC
var addon_version: String
var target: String  # "editor" or "runtime"
var endpoint_host: String = ""
var endpoint_port: int = 0
var sessions: Dictionary = {}  # session_id → LiveSession
var _methods: Dictionary = {}  # name → Callable (for direct lookup by Task 10)
var _started_at_usec: int
var _in_flight: Dictionary = {}  # call_id → LiveSession
var _next_call_id: int = 0

func _init(p_rpc: JSONRPC, p_addon_version: String, p_target: String) -> void:
	rpc = p_rpc
	addon_version = p_addon_version
	target = p_target
	_started_at_usec = Time.get_ticks_usec()

func set_endpoint(host: String, port: int) -> void:
	endpoint_host = host
	endpoint_port = port

func register_all() -> void:
	_register("repl.eval", _on_eval)
	_register("repl.validate", _on_validate)
	_register("repl.reset", _on_reset)
	_register("repl.cancel", _on_cancel)
	_register("repl.list_sessions", _on_list_sessions)
	_register("repl.info", _on_info)
	_register("repl.abilities", _on_abilities)
	_register("repl.get_ability", _on_get_ability)

func _register(name: String, callable: Callable) -> void:
	# We do NOT call `rpc.set_method(name, callable)` here — Godot's JSONRPC
	# uses `process_action` → `callv(args)` which is synchronous and cannot
	# `await`, and it has no hook for injecting per-peer state like our
	# `_send_notification` closure. JsonrpcServer dispatches via `_methods`
	# directly (see `methods_callable` below). The `rpc` field is kept only
	# for the JSONRPC.PARSE_ERROR / METHOD_NOT_FOUND / … constants and as a
	# stable handle for any future use that benefits from the JSONRPC class.
	_methods[name] = callable

func methods_callable(name: String) -> Callable:
	return _methods.get(name, Callable())

func _get_or_create_session(session_id: String) -> LiveSession:
	if not sessions.has(session_id):
		sessions[session_id] = LiveSession.new(session_id)
	return sessions[session_id]

func _on_eval(params: Dictionary) -> Variant:
	# Defensive: clients (notably misbehaving wrappers that send {"code":null}
	# when their -f file path doesn't resolve) used to crash on the
	# `var code: String = null` static-type assertion below, causing
	# `result: null` responses with no kind field — very confusing to debug.
	# Return a clean compile_error instead.
	var raw_code: Variant = params.get("code", "")
	if not (raw_code is String):
		return {
			"kind": "compile_error",
			"message": "params.code must be a String (got %s)" % typeof(raw_code),
			"line": -1,
			"output": [],
			"call_id": -1,
		}
	var code: String = raw_code
	var session_id: String = params.get("session", "default")
	var timeout_ms: int = params.get("timeout_ms", 60000)
	var serialize_opts: Dictionary = params.get("serialize", {}) if params.get("serialize", null) is Dictionary else {}
	var s := _get_or_create_session(session_id)
	_next_call_id += 1
	var call_id := _next_call_id
	_in_flight[call_id] = s

	# Collect print() output for this call. The closure captures call_id and
	# session_id so concurrent evals on different sessions stay distinguishable.
	# If the server passed a _send_notification callable (live TCP connection
	# path), forward each line as a repl.output JSONRPC notification so the
	# agent sees print() in real time.
	var output_buffer: Array = []
	var send_notif: Variant = params.get("_send_notification", null)
	var sink := func(line: String, stream: String) -> void:
		output_buffer.append({"line": line, "stream": stream})
		if send_notif is Callable and (send_notif as Callable).is_valid():
			(send_notif as Callable).call({
				"session": session_id,
				"call_id": call_id,
				"line": line,
				"stream": stream,
			})
	var capture := OutputCapture.get_instance()
	if capture != null:
		capture.set_current_call(session_id, call_id, sink)

	var result = await s.eval_async(code, timeout_ms, serialize_opts)

	if capture != null:
		capture.clear_current_call(call_id)
	_in_flight.erase(call_id)

	if result is Dictionary:
		result["output"] = output_buffer
		result["call_id"] = call_id
	return result

func _on_validate(params: Dictionary) -> Variant:
	var code: String = params.get("code", "")
	var session_id: String = params.get("session", "default")
	var s := _get_or_create_session(session_id)
	return s.validate(code)

func _on_reset(params: Dictionary) -> Variant:
	var session_id: String = params.get("session", "default")
	var cleared := 0
	if sessions.has(session_id):
		cleared = sessions[session_id].declaration_count()
		sessions[session_id].reset()
	return {"kind": "ok", "cleared_declarations": cleared}

func _on_cancel(params: Dictionary) -> Variant:
	var call_id: int = params.get("id", -1)
	if not _in_flight.has(call_id):
		return {"kind": "ok", "was_running": false}
	var s: LiveSession = _in_flight[call_id]
	s.request_cancel()
	return {"kind": "ok", "was_running": true}

func _on_list_sessions(_params: Dictionary) -> Variant:
	var list := []
	for sid in sessions.keys():
		var s: LiveSession = sessions[sid]
		list.append({"id": sid, "declarations": s.declaration_count()})
	return {"sessions": list}

func _on_info(_params: Dictionary) -> Variant:
	return {
		"godot_version": Engine.get_version_info()["string"],
		"addon_version": addon_version,
		"target": target,
		"endpoint": {"host": endpoint_host, "port": endpoint_port},
		"session_count": sessions.size(),
		"uptime_ms": (Time.get_ticks_usec() - _started_at_usec) / 1000,
		"capabilities": ["eval", "validate", "reset", "cancel", "list_sessions", "info", "output_stream"],
	}

func _on_abilities(_params: Dictionary) -> Variant:
	return {"abilities": AbilityRegistry.list()}

func _on_get_ability(params: Dictionary) -> Variant:
	var name: String = params.get("name", "")
	var ability = AbilityRegistry.get_ability(name)
	if ability == null:
		return {"error": "ability '%s' not found" % name}
	return ability

# ---- Cross-restart session persistence ----
#
# Plugins call save_all_sessions / load_all_sessions to persist the editor's
# session state to <proj>/.godot/repl_sessions/<id>.json across restarts.
# Each file is a single LiveSession.save_state() result encoded as JSON.

func save_all_sessions(dir_abs: String) -> int:
	var err := DirAccess.make_dir_recursive_absolute(dir_abs)
	if err != OK and err != ERR_ALREADY_EXISTS:
		push_warning("[godot-repl] cannot create sessions dir: err=%d" % err)
		return 0
	# Wipe stale files first so disabled / cleared sessions don't linger.
	var d := DirAccess.open(dir_abs)
	if d != null:
		for fname in d.get_files():
			if fname.ends_with(".json"):
				d.remove(fname)
	var written := 0
	for sid in sessions.keys():
		var s: LiveSession = sessions[sid]
		var state := s.save_state()
		var path := dir_abs + "/" + _safe_session_filename(sid) + ".json"
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f == null:
			push_warning("[godot-repl] cannot open session file: %s" % path)
			continue
		f.store_string(JSON.stringify(state, "  "))
		f.close()
		written += 1
	return written

func load_all_sessions(dir_abs: String) -> int:
	if not DirAccess.dir_exists_absolute(dir_abs):
		return 0
	var d := DirAccess.open(dir_abs)
	if d == null:
		return 0
	var loaded := 0
	for fname in d.get_files():
		if not fname.ends_with(".json"):
			continue
		var path := dir_abs + "/" + fname
		var text := FileAccess.get_file_as_string(path)
		var parsed = JSON.parse_string(text)
		if not (parsed is Dictionary):
			push_warning("[godot-repl] skipping malformed session file: %s" % path)
			continue
		var sid := fname.substr(0, fname.length() - 5)  # strip ".json"
		var s := _get_or_create_session(sid)
		if s.restore_state(parsed):
			loaded += 1
	return loaded

static func _safe_session_filename(sid: String) -> String:
	# Map slashes / dots / colons / non-printable to underscore so any session
	# id can become a filename on every OS.
	var out := ""
	for ch in sid:
		var c: int = ch.unicode_at(0)
		var is_safe := (c >= 0x30 and c <= 0x39) \
			or (c >= 0x41 and c <= 0x5A) \
			or (c >= 0x61 and c <= 0x7A) \
			or c == 0x2D or c == 0x5F  # '-' '_'
		out += ch if is_safe else "_"
	if out == "":
		out = "default"
	return out
