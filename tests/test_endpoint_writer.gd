extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const EndpointWriter = preload("res://../addons/godot-repl/endpoint_writer.gd")

var _tmp_root: String

func _init() -> void:
	TestHelper.reset()
	_setup()
	test_set_one_endpoint()
	test_set_two_endpoints()
	test_clear_endpoint()
	test_read_empty_returns_dict()
	test_atomicity_via_temp_file()
	test_dead_pid_filtered()
	_teardown()
	if TestHelper.failures() > 0:
		print("FAIL: test_endpoint_writer (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_endpoint_writer")
	quit(0)

func _setup() -> void:
	_tmp_root = OS.get_user_data_dir() + "/test_endpoint_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(_tmp_root + "/.godot")

func _teardown() -> void:
	var d := DirAccess.open(_tmp_root + "/.godot")
	if d:
		for f in d.get_files():
			d.remove(f)
	DirAccess.remove_absolute(_tmp_root + "/.godot")
	DirAccess.remove_absolute(_tmp_root)

func test_set_one_endpoint() -> void:
	var w = EndpointWriter.new(_tmp_root)
	w.set_endpoint("editor", "127.0.0.1", 6010)
	var data = w.read_all()
	TestHelper.assert_has_key(data, "editor", "has editor")
	TestHelper.assert_eq(data["editor"]["port"], 6010, "port=6010")
	TestHelper.assert_eq(data["editor"]["host"], "127.0.0.1", "host=localhost")

func test_set_two_endpoints() -> void:
	var w = EndpointWriter.new(_tmp_root)
	w.set_endpoint("editor", "127.0.0.1", 6010)
	w.set_endpoint("runtime", "127.0.0.1", 6011)
	var data = w.read_all()
	TestHelper.assert_eq(data["editor"]["port"], 6010, "editor port")
	TestHelper.assert_eq(data["runtime"]["port"], 6011, "runtime port")

func test_clear_endpoint() -> void:
	var w = EndpointWriter.new(_tmp_root)
	w.set_endpoint("editor", "127.0.0.1", 6010)
	w.set_endpoint("runtime", "127.0.0.1", 6011)
	w.clear_endpoint("runtime")
	var data = w.read_all()
	TestHelper.assert_has_key(data, "editor", "still has editor")
	TestHelper.assert_true(not data.has("runtime"), "runtime cleared")

func test_read_empty_returns_dict() -> void:
	var fresh_root = OS.get_user_data_dir() + "/test_endpoint_empty_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(fresh_root + "/.godot")
	var w = EndpointWriter.new(fresh_root)
	var data = w.read_all()
	TestHelper.assert_eq(typeof(data), TYPE_DICTIONARY, "returns dict")
	TestHelper.assert_eq(data.size(), 0, "empty")
	DirAccess.remove_absolute(fresh_root + "/.godot")
	DirAccess.remove_absolute(fresh_root)

func test_atomicity_via_temp_file() -> void:
	var w = EndpointWriter.new(_tmp_root)
	w.set_endpoint("editor", "127.0.0.1", 6010)
	var d := DirAccess.open(_tmp_root + "/.godot")
	TestHelper.assert_true(d.file_exists("repl_endpoint.json"), "final file present")
	TestHelper.assert_true(not d.file_exists("repl_endpoint.json.tmp"), "no leftover tmp")

func test_dead_pid_filtered() -> void:
	# Set a live entry (this process is alive). Then poison the file with a
	# stale entry whose pid won't exist (max int — guaranteed not in use).
	# read_all should return only the live one.
	var fresh_root = OS.get_user_data_dir() + "/test_endpoint_pid_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(fresh_root + "/.godot")
	var raw := {
		"editor":  {"host": "127.0.0.1", "port": 6010, "pid": OS.get_process_id(), "started_at": ""},
		"runtime": {"host": "127.0.0.1", "port": 6011, "pid": 2147483646, "started_at": ""},
	}
	var f := FileAccess.open(fresh_root + "/.godot/repl_endpoint.json", FileAccess.WRITE)
	f.store_string(JSON.stringify(raw))
	f.close()

	var w = EndpointWriter.new(fresh_root)
	var data = w.read_all()
	TestHelper.assert_has_key(data, "editor", "live editor entry kept")
	if OS.has_method("is_process_running"):
		TestHelper.assert_true(not data.has("runtime"), "dead runtime entry filtered (is_process_running available)")
	else:
		TestHelper.assert_has_key(data, "runtime", "dead-entry filtering disabled (no is_process_running)")

	DirAccess.remove_absolute(fresh_root + "/.godot/repl_endpoint.json")
	DirAccess.remove_absolute(fresh_root + "/.godot")
	DirAccess.remove_absolute(fresh_root)
