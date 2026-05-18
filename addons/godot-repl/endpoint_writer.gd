# Maintains <project_root>/.godot/repl_endpoint.json with atomic write
# (temp file + rename). Read-modify-write pattern keeps editor/runtime
# entries independent.
extends RefCounted
class_name GodotReplEndpointWriter

const _FILENAME := "repl_endpoint.json"

var _project_root: String

func _init(project_root: String) -> void:
	_project_root = project_root.rstrip("/").rstrip("\\")

func _file_path() -> String:
	return _project_root + "/.godot/" + _FILENAME

func _tmp_path() -> String:
	return _file_path() + ".tmp"

func read_all() -> Dictionary:
	# Returns the parsed endpoint.json with dead-pid entries scrubbed out.
	# A crashed editor / runtime leaves its entry behind; without this filter
	# clients would connect to a port that no longer listens.
	var raw := _read_raw()
	if raw.is_empty():
		return raw
	var clean := {}
	for role in raw.keys():
		var entry: Variant = raw[role]
		if not (entry is Dictionary):
			continue
		var pid: int = int((entry as Dictionary).get("pid", 0))
		if pid <= 0 or _pid_alive(pid):
			clean[role] = entry
	return clean

func _read_raw() -> Dictionary:
	var path := _file_path()
	if not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var text := f.get_as_text()
	f.close()
	if text.strip_edges() == "":
		return {}
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_warning("[godot-repl] malformed endpoint.json, ignoring: %s" % text)
		return {}
	return parsed

func _pid_alive(pid: int) -> bool:
	# OS.is_process_running is available in Godot 4.4+. Fall back to "assume
	# alive" on older versions so we don't accidentally discard live entries.
	if OS.has_method("is_process_running"):
		return OS.is_process_running(pid)
	return true

func set_endpoint(role: String, host: String, port: int) -> void:
	var data := read_all()
	data[role] = {
		"host": host,
		"port": port,
		"pid": OS.get_process_id(),
		"started_at": Time.get_datetime_string_from_system(true),
	}
	_write_atomic(data)

func clear_endpoint(role: String) -> void:
	var data := read_all()
	if data.has(role):
		data.erase(role)
	if data.is_empty():
		# When no endpoints remain, delete the file outright. Writing `{}` would
		# briefly expose pollers to a "file exists but no endpoints" state that's
		# easy to misread as "the file is up to date but the endpoint is gone";
		# absence is unambiguous. Triggered most often by `--headless --quit`
		# during bootstrap validation: plugin._enter_tree sets editor endpoint,
		# plugin._exit_tree clears it, file is left empty until the next real
		# editor launch repopulates it.
		var d := DirAccess.open(_project_root + "/.godot")
		if d != null and d.file_exists(_FILENAME):
			d.remove(_FILENAME)
		return
	_write_atomic(data)

func _write_atomic(data: Dictionary) -> void:
	var dir_path := _project_root + "/.godot"
	if not DirAccess.dir_exists_absolute(dir_path):
		var err := DirAccess.make_dir_recursive_absolute(dir_path)
		if err != OK:
			push_error("[godot-repl] cannot create .godot dir: err=%d" % err)
			return
	var tmp_path := _tmp_path()
	var final_path := _file_path()
	var f := FileAccess.open(tmp_path, FileAccess.WRITE)
	if f == null:
		push_error("[godot-repl] cannot open tmp endpoint file")
		return
	f.store_string(JSON.stringify(data, "  "))
	f.close()
	var d := DirAccess.open(dir_path)
	if d == null:
		push_error("[godot-repl] cannot open .godot dir for write")
		return
	if d.file_exists(_FILENAME):
		var rm_err := d.remove(_FILENAME)
		if rm_err != OK:
			push_error("[godot-repl] cannot remove old endpoint file: err=%d (tmp left at %s)" % [rm_err, tmp_path])
			return
	var rn_err := d.rename(_FILENAME + ".tmp", _FILENAME)
	if rn_err != OK:
		push_error("[godot-repl] rename endpoint .tmp → final failed: err=%d (tmp left at %s)" % [rn_err, tmp_path])
