extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const JsonrpcServer = preload("res://../addons/godot-repl/server/jsonrpc_server.gd")

func _init() -> void:
	TestHelper.reset()
	# Defer so the engine finishes initializing the main loop before async ops.
	call_deferred("_start")

func _start() -> void:
	await _run()
	if TestHelper.failures() > 0:
		print("FAIL: test_jsonrpc_server_smoke (%d)" % TestHelper.failures())
		quit(1)
	else:
		print("PASS: test_jsonrpc_server_smoke")
		quit(0)

func _wait(secs: float) -> void:
	await create_timer(secs).timeout

func _run() -> void:
	var srv = JsonrpcServer.new(17777, "127.0.0.1", "editor", "0.1.0")
	get_root().add_child(srv)
	var err = srv.start()
	if err != OK:
		push_error("server start failed: %d" % err)
		TestHelper.assert_true(false, "server start")
		srv.queue_free()
		return

	# Give the worker thread a beat to enter accept loop.
	await _wait(0.2)

	# Connect a client.
	var client := StreamPeerTCP.new()
	client.connect_to_host("127.0.0.1", 17777)
	var attempts := 0
	while client.get_status() != StreamPeerTCP.STATUS_CONNECTED and attempts < 50:
		await _wait(0.05)
		client.poll()
		attempts += 1
	TestHelper.assert_eq(client.get_status(), StreamPeerTCP.STATUS_CONNECTED, "connected")
	if client.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		push_error("failed to connect to server after %d attempts" % attempts)
		srv.stop()
		srv.queue_free()
		return

	# Send a repl.info request.
	var req := JSON.stringify({"jsonrpc": "2.0", "method": "repl.info", "params": {}, "id": 1}) + "\n"
	client.put_data(req.to_utf8_buffer())

	# Read response (wait up to 5 seconds = 100 x 50ms).
	var buf := PackedByteArray()
	attempts = 0
	while attempts < 100:
		await _wait(0.05)
		client.poll()
		var available := client.get_available_bytes()
		if available > 0:
			var got = client.get_data(available)
			if got[0] == OK:
				buf.append_array(got[1])
			if buf.find(0x0A) >= 0:
				break
		attempts += 1

	var line_end := buf.find(0x0A)
	TestHelper.assert_true(line_end > 0, "response received")
	if line_end > 0:
		var line_bytes := buf.slice(0, line_end)
		var line := line_bytes.get_string_from_utf8()
		var resp = JSON.parse_string(line)
		TestHelper.assert_true(resp is Dictionary, "response is dict")
		if resp is Dictionary:
			TestHelper.assert_eq(resp.get("id"), 1, "id matched")
			var result = resp.get("result")
			TestHelper.assert_true(result is Dictionary, "result is dict")
			if result is Dictionary:
				TestHelper.assert_eq(result.get("target"), "editor", "target editor")

	# Test unknown method returns error.
	var req2 := JSON.stringify({"jsonrpc": "2.0", "method": "repl.nonexistent", "params": {}, "id": 2}) + "\n"
	client.put_data(req2.to_utf8_buffer())

	buf = PackedByteArray()
	attempts = 0
	while attempts < 60:
		await _wait(0.05)
		client.poll()
		var available := client.get_available_bytes()
		if available > 0:
			var got = client.get_data(available)
			if got[0] == OK:
				buf.append_array(got[1])
			if buf.find(0x0A) >= 0:
				break
		attempts += 1

	line_end = buf.find(0x0A)
	TestHelper.assert_true(line_end > 0, "error response received")
	if line_end > 0:
		var line_bytes := buf.slice(0, line_end)
		var line := line_bytes.get_string_from_utf8()
		var resp2 = JSON.parse_string(line)
		TestHelper.assert_true(resp2 is Dictionary, "error response is dict")
		if resp2 is Dictionary:
			TestHelper.assert_true(resp2.has("error"), "has error field")
			TestHelper.assert_eq(resp2.get("id"), 2, "error id matched")

	srv.stop()
	srv.queue_free()
