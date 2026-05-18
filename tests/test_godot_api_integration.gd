extends SceneTree

# End-to-end integration: drives MethodRegistry as the agent would (modulo TCP),
# but the eval'd code calls real Godot APIs (Engine, ProjectSettings, Vector2,
# Node, ResourceLoader, ...) — not just arithmetic. Verifies the full eval
# pipeline (classify → hot-reload → call → serialize) interoperates correctly
# with the engine's public surface.

const TestHelper = preload("res://_test_helpers.gd")
const MethodRegistry = preload("res://../addons/godot-repl/server/method_registry.gd")
const OutputCapture = preload("res://../addons/godot-repl/evaluator/output_capture.gd")

func _init() -> void:
	TestHelper.reset()
	OutputCapture.install(OutputCapture)
	call_deferred("_start")

func _start() -> void:
	await _run()
	OutputCapture.uninstall()
	if TestHelper.failures() > 0:
		print("FAIL: test_godot_api_integration (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_godot_api_integration")
	quit(0)

func _run() -> void:
	var rpc := JSONRPC.new()
	var reg = MethodRegistry.new(rpc, "0.2.2", "editor")
	reg.register_all()

	# ─── Engine version ────────────────────────────────────────────────
	var r1 = await reg._on_eval({"code": "Engine.get_version_info().major"})
	TestHelper.assert_eq(r1["kind"], "value", "version.major: kind=value")
	TestHelper.assert_true(int(r1["value"]) >= 4, "version.major >= 4 (got %s)" % str(r1["value"]))

	var r2 = await reg._on_eval({"code": "Engine.get_version_info().string"})
	TestHelper.assert_eq(r2["kind"], "value", "version.string: kind=value")
	TestHelper.assert_eq(typeof(r2["value"]), TYPE_STRING, "version string is String")
	TestHelper.assert_match(str(r2["value"]), "4.", "version string contains '4.'")

	# ─── Multi-statement body with loop ─────────────────────────────────
	var r3 = await reg._on_eval({"code": "var n = 0\nfor i in range(10): n += i\nreturn n"})
	TestHelper.assert_eq(r3["value"], 45, "sum of 0..9 = 45")

	# ─── Object creation + inspection ───────────────────────────────────
	var r4 = await reg._on_eval({"code": "var node = Node.new()\nnode.name = \"TestNode\"\nreturn node.name"})
	TestHelper.assert_eq(r4["value"], "TestNode", "Node.name set then read")

	# ─── Built-in math types (Vector2, Color) ───────────────────────────
	var r5 = await reg._on_eval({"code": "Vector2(3, 4).length()"})
	TestHelper.assert_eq(r5["kind"], "value", "Vector2.length: kind=value")
	TestHelper.assert_true(abs(float(r5["value"]) - 5.0) < 0.01, "(3,4).length() ≈ 5.0 (got %s)" % str(r5["value"]))

	# Vector2 round-trips as a typed dict via ResultSerializer.
	var r6 = await reg._on_eval({"code": "Vector2(1.5, 2.5)"})
	TestHelper.assert_eq(r6["kind"], "value", "Vector2 literal: kind=value")
	var v6 = r6["value"]
	TestHelper.assert_eq(typeof(v6), TYPE_DICTIONARY, "Vector2 serialized as Dict")
	TestHelper.assert_eq(v6.get("_type", ""), "Vector2", "_type=Vector2")
	TestHelper.assert_true(abs(float(v6.get("x", 0)) - 1.5) < 0.01, "x=1.5")
	TestHelper.assert_true(abs(float(v6.get("y", 0)) - 2.5) < 0.01, "y=2.5")

	# ─── ProjectSettings access ─────────────────────────────────────────
	var r7 = await reg._on_eval({"code": "ProjectSettings.has_setting(\"application/config/name\")"})
	TestHelper.assert_eq(r7["value"], true, "ProjectSettings.has_setting(application/config/name)")

	var r8 = await reg._on_eval({"code": "ProjectSettings.get_setting(\"application/config/name\")"})
	TestHelper.assert_eq(r8["kind"], "value", "ProjectSettings.get_setting: kind=value")
	TestHelper.assert_eq(str(r8["value"]), "godot-repl-tests", "project name from tests/project.godot")

	# ─── Engine singletons ──────────────────────────────────────────────
	var r9 = await reg._on_eval({"code": "Engine.has_singleton(\"OS\")"})
	TestHelper.assert_eq(r9["value"], true, "Engine has OS singleton")

	# ─── Cross-call value persistence using a REAL engine call ──────────
	await reg._on_eval({"code": "var saved_major = Engine.get_version_info().major"})
	var r10 = await reg._on_eval({"code": "saved_major"})
	TestHelper.assert_true(int(r10["value"]) >= 4, "saved_major persisted across calls")

	# ─── Compound assignment persistence (regression check) ──────────────
	await reg._on_eval({"code": "var counter = 0"})
	await reg._on_eval({"code": "counter += 5"})
	await reg._on_eval({"code": "counter += 7"})
	var r10b = await reg._on_eval({"code": "counter"})
	TestHelper.assert_eq(r10b.get("kind", ""), "value", "counter read: kind=value")
	TestHelper.assert_eq(r10b.get("value", -1), 12, "counter += persists (got %s)" % str(r10b.get("value", null)))

	# ─── Cross-call func definition + invocation with engine API ────────
	await reg._on_eval({"code": "func os_name(): return OS.get_name()"})
	var r11 = await reg._on_eval({"code": "os_name()"})
	TestHelper.assert_eq(r11["kind"], "value", "user-defined func calling OS: kind=value")
	TestHelper.assert_eq(typeof(r11["value"]), TYPE_STRING, "OS.get_name() returns String")
	# OS.get_name() returns one of "Windows", "Linux", "macOS", "iOS", "Android", "Web"
	var os_name_val := str(r11["value"])
	var known_oses := ["Windows", "Linux", "macOS", "iOS", "Android", "Web", "FreeBSD", "OpenBSD", "NetBSD"]
	TestHelper.assert_true(known_oses.has(os_name_val), "OS.get_name() returned a known platform (got '%s')" % os_name_val)

	# ─── MainLoop introspection ─────────────────────────────────────────
	var r12 = await reg._on_eval({"code": "Engine.get_main_loop() is SceneTree"})
	TestHelper.assert_eq(r12["value"], true, "main loop is SceneTree")

	# ─── Array + Dictionary serialization ───────────────────────────────
	var r13 = await reg._on_eval({"code": "[1, 2, 3].size()"})
	TestHelper.assert_eq(r13["value"], 3, "array size")

	var r14 = await reg._on_eval({"code": "{\"a\": 1, \"b\": 2}.size()"})
	TestHelper.assert_eq(r14["value"], 2, "dictionary size")

	# ─── String methods ─────────────────────────────────────────────────
	var r15 = await reg._on_eval({"code": "\"hello world\".to_upper()"})
	TestHelper.assert_eq(r15["value"], "HELLO WORLD", "String.to_upper()")

	var r16 = await reg._on_eval({"code": "\"a,b,c\".split(\",\").size()"})
	TestHelper.assert_eq(r16["value"], 3, "String.split() yields 3 parts")

	# ─── Engine frame counter (proves we're really in a running engine) ─
	var r17 = await reg._on_eval({"code": "Engine.get_frames_drawn()"})
	TestHelper.assert_eq(r17["kind"], "value", "Engine.get_frames_drawn(): kind=value")
	TestHelper.assert_eq(typeof(r17["value"]), TYPE_INT, "frames_drawn is int")

	# ─── ResourceUID (Godot 4.4+) — best-effort, skip if unavailable ────
	var r18 = await reg._on_eval({"code": "typeof(ResourceUID)"})
	TestHelper.assert_eq(r18["kind"], "value", "ResourceUID type query: kind=value")

	# ─── repl.validate against real engine code ─────────────────────────
	var v1 = reg._on_validate({"code": "Engine.get_version_info().major"})
	TestHelper.assert_eq(v1["kind"], "compile_ok", "validate accepts real engine call")
	var v2 = reg._on_validate({"code": "Engine.get_version_info("})  # truncated
	TestHelper.assert_eq(v2["kind"], "compile_error", "validate rejects truncated source")

	# ─── repl.info reports a real Godot version, not a stub ─────────────
	var info = reg._on_info({})
	TestHelper.assert_eq(info.get("target", ""), "editor", "info.target=editor")
	TestHelper.assert_match(str(info.get("godot_version", "")), "4.", "info.godot_version contains '4.'")
