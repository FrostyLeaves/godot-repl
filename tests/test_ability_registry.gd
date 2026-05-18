extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const AbilityRegistry = preload("res://../addons/godot-repl/ability_registry.gd")
const MethodRegistry = preload("res://../addons/godot-repl/server/method_registry.gd")

func _init() -> void:
	TestHelper.reset()
	# Static state may carry over between tests in the same process; clear.
	AbilityRegistry.clear_all()
	test_register_and_list()
	test_register_replaces_same_name()
	test_get_returns_full_manifest()
	test_get_unknown_returns_null()
	test_unregister_removes_entry()
	test_clear_all()
	test_disk_mirror_written()
	test_method_registry_repl_abilities()
	test_method_registry_repl_get_ability()
	AbilityRegistry.clear_all()
	if TestHelper.failures() > 0:
		print("FAIL: test_ability_registry (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_ability_registry")
	quit(0)

func test_register_and_list() -> void:
	AbilityRegistry.register({
		"name": "godot-agent-vision",
		"description": "screen capture / OCR",
		"version": "1.0",
		"doc": "# Vision\n\nDetailed docs here.",
	})
	var list = AbilityRegistry.list()
	TestHelper.assert_eq(list.size(), 1, "one ability")
	TestHelper.assert_eq(list[0].get("name", ""), "godot-agent-vision", "name in list")
	TestHelper.assert_eq(list[0].get("description", ""), "screen capture / OCR", "desc in list")
	# Tier-1 list intentionally omits the full doc.
	TestHelper.assert_true(not list[0].has("doc"), "list entry has no doc payload")

func test_register_replaces_same_name() -> void:
	AbilityRegistry.register({"name": "x", "description": "first", "version": "1"})
	AbilityRegistry.register({"name": "x", "description": "second", "version": "2"})
	var list = AbilityRegistry.list()
	var found_x := 0
	for e in list:
		if e.get("name", "") == "x":
			found_x += 1
			TestHelper.assert_eq(e.get("description", ""), "second", "x replaced (not duplicated)")
	TestHelper.assert_eq(found_x, 1, "exactly one x entry")
	AbilityRegistry.unregister("x")

func test_get_returns_full_manifest() -> void:
	var got = AbilityRegistry.get_ability("godot-agent-vision")
	TestHelper.assert_eq(typeof(got), TYPE_DICTIONARY, "got dict")
	TestHelper.assert_match(got.get("doc", ""), "Detailed docs", "doc body present in get response")

func test_get_unknown_returns_null() -> void:
	var got = AbilityRegistry.get_ability("does-not-exist")
	TestHelper.assert_eq(got, null, "null for unknown name")

func test_unregister_removes_entry() -> void:
	AbilityRegistry.unregister("godot-agent-vision")
	var got = AbilityRegistry.get_ability("godot-agent-vision")
	TestHelper.assert_eq(got, null, "gone after unregister")

func test_clear_all() -> void:
	AbilityRegistry.register({"name": "a", "description": "a"})
	AbilityRegistry.register({"name": "b", "description": "b"})
	AbilityRegistry.clear_all()
	TestHelper.assert_eq(AbilityRegistry.list().size(), 0, "list empty after clear")

func test_disk_mirror_written() -> void:
	AbilityRegistry.register({
		"name": "disk-probe",
		"description": "tests disk mirror",
		"version": "0.1",
		"doc": "# disk-probe\n\nbody",
	})
	var dir := ProjectSettings.globalize_path("res://") + ".godot/repl_abilities"
	var idx_path := dir + "/index.json"
	var md_path := dir + "/disk-probe.md"
	TestHelper.assert_true(FileAccess.file_exists(idx_path), "index.json mirrored to disk")
	TestHelper.assert_true(FileAccess.file_exists(md_path), "disk-probe.md mirrored to disk")
	var idx_text := FileAccess.get_file_as_string(idx_path)
	TestHelper.assert_match(idx_text, "disk-probe", "index.json contains entry name")
	var md_text := FileAccess.get_file_as_string(md_path)
	TestHelper.assert_match(md_text, "# disk-probe", "md content correct")
	AbilityRegistry.unregister("disk-probe")
	# After unregister the per-ability .md should be purged.
	TestHelper.assert_true(not FileAccess.file_exists(md_path), "stale .md purged after unregister")

func test_method_registry_repl_abilities() -> void:
	AbilityRegistry.register({"name": "m1", "description": "rpc test", "version": "1"})
	var rpc := JSONRPC.new()
	var reg = MethodRegistry.new(rpc, "0.1.0", "editor")
	reg.register_all()
	var result = reg._on_abilities({})
	TestHelper.assert_true(result.has("abilities"), "response has abilities key")
	var entries: Array = result["abilities"]
	var saw_m1 := false
	for e in entries:
		if e.get("name", "") == "m1":
			saw_m1 = true
			break
	TestHelper.assert_true(saw_m1, "m1 in returned list")
	AbilityRegistry.unregister("m1")

func test_method_registry_repl_get_ability() -> void:
	AbilityRegistry.register({"name": "m2", "description": "rpc test 2", "doc": "# m2"})
	var rpc := JSONRPC.new()
	var reg = MethodRegistry.new(rpc, "0.1.0", "editor")
	reg.register_all()
	var hit = reg._on_get_ability({"name": "m2"})
	TestHelper.assert_eq(hit.get("name", ""), "m2", "get_ability returns the manifest")
	TestHelper.assert_match(hit.get("doc", ""), "# m2", "doc body present")
	var miss = reg._on_get_ability({"name": "nope"})
	TestHelper.assert_true(miss.has("error"), "miss returns error key")
	AbilityRegistry.unregister("m2")
