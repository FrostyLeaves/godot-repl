extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const LiveSession = preload("res://../addons/godot-repl/evaluator/live_session.gd")
const MethodRegistry = preload("res://../addons/godot-repl/server/method_registry.gd")

# Cross-restart persistence: save_state/restore_state round-trip on a single
# LiveSession, then bulk save_all_sessions/load_all_sessions on a Registry.

func _init() -> void:
	TestHelper.reset()
	test_save_then_restore_into_fresh_session()
	test_funcs_survive_round_trip()
	test_class_definition_survives()
	test_bulk_save_then_load_via_registry()
	test_restore_refuses_malformed_state()
	if TestHelper.failures() > 0:
		print("FAIL: test_session_persistence (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_session_persistence")
	quit(0)

func test_save_then_restore_into_fresh_session() -> void:
	var a = LiveSession.new("a")
	a.eval("var x = 42")
	a.eval("var greeting = \"hi\"")
	var state := a.save_state()
	TestHelper.assert_true(state.has("source"), "state has source")
	TestHelper.assert_true(state.has("declarations_by_name"), "state has decls")
	TestHelper.assert_true(state.has("ordered_decl_keys"), "state has keys")

	var b = LiveSession.new("b")
	var ok := b.restore_state(state)
	TestHelper.assert_true(ok, "restore returns true")
	var r1 = b.eval("x")
	TestHelper.assert_eq(r1.get("kind", ""), "value", "x reads back as value")
	TestHelper.assert_eq(r1.get("value", -1), 42, "x = 42 after restore")
	var r2 = b.eval("greeting")
	TestHelper.assert_eq(r2.get("value", ""), "hi", "greeting = hi after restore")

func test_funcs_survive_round_trip() -> void:
	var a = LiveSession.new("a2")
	a.eval("func triple(n): return n * 3")
	var state := a.save_state()
	var b = LiveSession.new("b2")
	b.restore_state(state)
	var r = b.eval("triple(7)")
	TestHelper.assert_eq(r.get("value", -1), 21, "func triple persisted")

func test_class_definition_survives() -> void:
	var a = LiveSession.new("a3")
	a.eval("class Thing:\n\tvar n = 9")
	var state := a.save_state()
	var b = LiveSession.new("b3")
	b.restore_state(state)
	var r = b.eval("Thing.new().n")
	TestHelper.assert_eq(r.get("value", -1), 9, "class Thing persisted")

func test_bulk_save_then_load_via_registry() -> void:
	var dir := OS.get_user_data_dir() + "/test_repl_sessions_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(dir)

	# Build registry A with two sessions, save.
	var rpc1 := JSONRPC.new()
	var reg1 = MethodRegistry.new(rpc1, "0.1.0", "editor")
	reg1.register_all()
	reg1._get_or_create_session("default").eval("var alpha = 100")
	reg1._get_or_create_session("scratch").eval("var beta = 200")
	var saved := reg1.save_all_sessions(dir)
	TestHelper.assert_eq(saved, 2, "saved two sessions")
	TestHelper.assert_true(FileAccess.file_exists(dir + "/default.json"), "default.json on disk")
	TestHelper.assert_true(FileAccess.file_exists(dir + "/scratch.json"), "scratch.json on disk")

	# Build registry B (fresh) and load.
	var rpc2 := JSONRPC.new()
	var reg2 = MethodRegistry.new(rpc2, "0.1.0", "editor")
	reg2.register_all()
	var loaded := reg2.load_all_sessions(dir)
	TestHelper.assert_eq(loaded, 2, "loaded two sessions")
	var a = reg2._get_or_create_session("default").eval("alpha")
	TestHelper.assert_eq(a.get("value", -1), 100, "alpha restored to default session")
	var b = reg2._get_or_create_session("scratch").eval("beta")
	TestHelper.assert_eq(b.get("value", -1), 200, "beta restored to scratch session")

	# Cleanup.
	var d := DirAccess.open(dir)
	if d != null:
		for f in d.get_files():
			d.remove(f)
	DirAccess.remove_absolute(dir)

func test_restore_refuses_malformed_state() -> void:
	var s = LiveSession.new("a4")
	s.eval("var x = 1")
	var ok := s.restore_state({"only_one_field": "garbage"})
	TestHelper.assert_true(not ok, "restore returns false on bad state")
	# Original state should still work.
	var r = s.eval("x")
	TestHelper.assert_eq(r.get("value", -1), 1, "x = 1 still intact")
