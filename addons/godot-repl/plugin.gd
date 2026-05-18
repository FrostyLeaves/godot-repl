@tool
extends EditorPlugin

const JsonrpcServer = preload("server/jsonrpc_server.gd")
const EndpointWriter = preload("endpoint_writer.gd")
const OutputCapture = preload("evaluator/output_capture.gd")

const ADDON_VERSION := "0.0.1"
const SESSIONS_SUBDIR := ".godot/repl_sessions"
const DEFAULT_PORT := 6010
const MAX_PORT := 6020
const RUNTIME_AUTOLOAD_NAME := "GodotReplRuntime"
const RUNTIME_AUTOLOAD_PATH := "res://addons/godot-repl/runtime/godot_repl_runtime.gd"

# EditorSettings keys — these are auto-created on first read if absent.
const SETTING_PORT := "network/godot_repl/port"
const SETTING_LIVENESS_INTERVAL := "network/godot_repl/runtime_liveness_seconds"

var _server: JsonrpcServer
var _endpoint_writer: EndpointWriter
var _bound_port: int = -1
var _runtime_was_alive: bool = false
var _liveness_timer: Timer

func _enter_tree() -> void:
	OutputCapture.install(OutputCapture)
	var project_root := ProjectSettings.globalize_path("res://")
	_endpoint_writer = EndpointWriter.new(project_root)

	# Resolve preferred port from EditorSettings, falling back to DEFAULT_PORT.
	# Editor settings persist across editor restarts so users can pin a port
	# (avoiding clashes with their own dev servers).
	var pref_port := _read_editor_setting_int(SETTING_PORT, DEFAULT_PORT)
	var port_range_start: int = pref_port
	var port_range_end: int = pref_port + (MAX_PORT - DEFAULT_PORT)

	for p in range(port_range_start, port_range_end + 1):
		_server = JsonrpcServer.new(p, "127.0.0.1", "editor", ADDON_VERSION)
		add_child(_server)
		var err := _server.start()
		if err == OK:
			_bound_port = p
			break
		remove_child(_server)
		_server.queue_free()
		_server = null

	if _bound_port < 0:
		push_error("[godot-repl] could not bind any port in [%d, %d]" % [port_range_start, port_range_end])
		return

	_endpoint_writer.set_endpoint("editor", "127.0.0.1", _bound_port)
	add_autoload_singleton(RUNTIME_AUTOLOAD_NAME, RUNTIME_AUTOLOAD_PATH)

	# Restore any sessions persisted from a previous editor run.
	var sessions_dir := ProjectSettings.globalize_path("res://") + SESSIONS_SUBDIR
	var restored := _server.registry.load_all_sessions(sessions_dir)
	if restored > 0:
		print("[godot-repl] restored %d session(s) from %s" % [restored, sessions_dir])

	# Listen for project script changes — broadcast repl.reload so agents
	# know their session's references to live scripts may be stale.
	# Godot 4.x EditorFileSystem always has both signals (see
	# editor_file_system.cpp ADD_SIGNAL). `sources_changed(exist: bool)` fires
	# on any source-file change and is what we want.
	var fs := get_editor_interface().get_resource_filesystem()
	if fs != null and not fs.sources_changed.is_connected(_on_fs_sources_changed):
		fs.sources_changed.connect(_on_fs_sources_changed)

	# Periodic liveness check: every N seconds, see if the runtime entry in
	# endpoint.json is stale (process exited without clearing). If so, scrub
	# the file and broadcast a repl.reload notification so agents resync.
	var interval := _read_editor_setting_float(SETTING_LIVENESS_INTERVAL, 2.0)
	_liveness_timer = Timer.new()
	_liveness_timer.one_shot = false
	_liveness_timer.wait_time = max(0.5, interval)
	add_child(_liveness_timer)
	_liveness_timer.timeout.connect(_on_liveness_tick)
	_liveness_timer.start()

	print("[godot-repl] editor endpoint listening on 127.0.0.1:%d" % _bound_port)

func _exit_tree() -> void:
	if _liveness_timer != null:
		_liveness_timer.stop()
		_liveness_timer.queue_free()
		_liveness_timer = null

	# Disconnect filesystem signal if connected.
	var fs := get_editor_interface().get_resource_filesystem()
	if fs != null and fs.sources_changed.is_connected(_on_fs_sources_changed):
		fs.sources_changed.disconnect(_on_fs_sources_changed)

	# Persist sessions BEFORE we tear down the server.
	if _server != null:
		var sessions_dir := ProjectSettings.globalize_path("res://") + SESSIONS_SUBDIR
		var saved := _server.registry.save_all_sessions(sessions_dir)
		if saved > 0:
			print("[godot-repl] persisted %d session(s) to %s" % [saved, sessions_dir])

	remove_autoload_singleton(RUNTIME_AUTOLOAD_NAME)
	if _endpoint_writer:
		_endpoint_writer.clear_endpoint("editor")
	if _server:
		_server.stop()
		remove_child(_server)
		_server.queue_free()
		_server = null
	OutputCapture.uninstall()
	print("[godot-repl] editor endpoint stopped")

# ---- Signal handlers ----

func _on_fs_sources_changed(_exist: bool) -> void:
	if _server != null:
		_server.broadcast_notification("repl.reload", {"reason": "sources_changed"})

func _on_liveness_tick() -> void:
	if _endpoint_writer == null or _server == null:
		return
	var data := _endpoint_writer.read_all()
	# Detect runtime endpoint transitions (alive → dead): EndpointWriter
	# already filters dead pids on read, so disappearance from `data` after
	# previously being present means the runtime crashed or stopped.
	var has_runtime := data.has("runtime")
	if _runtime_was_alive and not has_runtime:
		_server.broadcast_notification("repl.reload", {"reason": "runtime_endpoint_gone"})
	_runtime_was_alive = has_runtime

# ---- EditorSettings helpers ----

func _editor_settings():
	if Engine.has_singleton("EditorInterface"):
		return EditorInterface.get_editor_settings()
	return null

func _read_editor_setting_int(key: String, default_value: int) -> int:
	var es = _editor_settings()
	if es == null:
		return default_value
	if not es.has_setting(key):
		es.set_setting(key, default_value)
		return default_value
	return int(es.get_setting(key))

func _read_editor_setting_float(key: String, default_value: float) -> float:
	var es = _editor_settings()
	if es == null:
		return default_value
	if not es.has_setting(key):
		es.set_setting(key, default_value)
		return default_value
	return float(es.get_setting(key))
