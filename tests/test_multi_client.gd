extends SceneTree

# Verify two TCP clients can connect to the same JsonrpcServer simultaneously
# and each gets its own correct responses. Same-session requests share state
# (one session pool); different sessions stay isolated.

const TestHelper = preload("res://_test_helpers.gd")
const JsonrpcServer = preload("res://../addons/godot-repl/server/jsonrpc_server.gd")
const OutputCapture = preload("res://../addons/godot-repl/evaluator/output_capture.gd")

const PORT := 17892
const HOST := "127.0.0.1"

var _server: JsonrpcServer

func _init() -> void:
	TestHelper.reset()
	OutputCapture.install(OutputCapture)
	call_deferred("_start")

func _start() -> void:
	await _run()
	OutputCapture.uninstall()
	if _server != null:
		_server.stop()
	if TestHelper.failures() > 0:
		print("FAIL: test_multi_client (%d)" % TestHelper.failures())
		quit(1)
		return
	print("PASS: test_multi_client")
	quit(0)

func _run() -> void:
	_server = JsonrpcServer.new(PORT, HOST, "editor", "0.3.0")
	get_root().add_child(_server)
	var err := _server.start()
	if err != OK:
		TestHelper.assert_eq(err, OK, "server start")
		return
	await create_timer(0.2).timeout

	# Two clients, each its own connection.
	var c1 := await _connect_client()
	var c2 := await _connect_client()
	TestHelper.assert_eq(c1.get_status(), StreamPeerTCP.STATUS_CONNECTED, "client1 connected")
	TestHelper.assert_eq(c2.get_status(), StreamPeerTCP.STATUS_CONNECTED, "client2 connected")

	# Each client sets a value in its OWN session.
	var r1a = await _request_on(c1, 1, "repl.eval", {"code": "var who = \"alice\"", "session": "alice"})
	TestHelper.assert_eq(r1a.get("kind", ""), "value", "alice declared")
	var r2a = await _request_on(c2, 100, "repl.eval", {"code": "var who = \"bob\"", "session": "bob"})
	TestHelper.assert_eq(r2a.get("kind", ""), "value", "bob declared")

	# Now ask each "who" — they should see their own session's value.
	var r1b = await _request_on(c1, 2, "repl.eval", {"code": "who", "session": "alice"})
	TestHelper.assert_eq(str(r1b.get("value", "")), "alice", "client1 sees its own session value")
	var r2b = await _request_on(c2, 101, "repl.eval", {"code": "who", "session": "bob"})
	TestHelper.assert_eq(str(r2b.get("value", "")), "bob", "client2 sees its own session value")

	# Same-session shared state: client2 reads what client1 wrote into the
	# 'shared' session.
	await _request_on(c1, 3, "repl.eval", {"code": "var counter = 99", "session": "shared"})
	var r2c = await _request_on(c2, 102, "repl.eval", {"code": "counter", "session": "shared"})
	TestHelper.assert_eq(r2c.get("value", -1), 99, "client2 reads client1's write in shared session")

	# Both clients ping repl.info concurrently; both responses arrive with
	# the right id (not mixed up).
	_send_raw(c1, '{"jsonrpc":"2.0","method":"repl.info","params":{},"id":555}')
	_send_raw(c2, '{"jsonrpc":"2.0","method":"repl.info","params":{},"id":666}')
	var info1 = await _await_response(c1, 555)
	var info2 = await _await_response(c2, 666)
	TestHelper.assert_eq(info1.get("id", 0), 555, "c1 info id=555 (not crosstalk)")
	TestHelper.assert_eq(info2.get("id", 0), 666, "c2 info id=666 (not crosstalk)")
	TestHelper.assert_eq(info1.get("result", {}).get("target", ""), "editor", "c1 sees editor target")
	TestHelper.assert_eq(info2.get("result", {}).get("target", ""), "editor", "c2 sees editor target")

	c1.disconnect_from_host()
	c2.disconnect_from_host()

func _connect_client() -> StreamPeerTCP:
	var c := StreamPeerTCP.new()
	c.connect_to_host(HOST, PORT)
	for i in 50:
		c.poll()
		if c.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			break
		await create_timer(0.05).timeout
	return c

# Per-client read buffer (keyed by Object's instance_id of the StreamPeerTCP).
var _bufs: Dictionary = {}

func _send_raw(client: StreamPeerTCP, line: String) -> void:
	client.put_data((line + "\n").to_utf8_buffer())

func _await_response(client: StreamPeerTCP, match_id: int) -> Dictionary:
	var inst_id := client.get_instance_id()
	if not _bufs.has(inst_id):
		_bufs[inst_id] = PackedByteArray()
	var buf: PackedByteArray = _bufs[inst_id]
	for i in 400:
		await create_timer(0.05).timeout
		client.poll()
		var avail := client.get_available_bytes()
		if avail > 0:
			var got = client.get_data(avail)
			if got is Array and got.size() >= 2:
				buf.append_array(got[1])
				_bufs[inst_id] = buf
		while true:
			var nl := buf.find(0x0A)
			if nl < 0:
				break
			var line := buf.slice(0, nl).get_string_from_utf8()
			buf = buf.slice(nl + 1)
			_bufs[inst_id] = buf
			var parsed = JSON.parse_string(line)
			if not (parsed is Dictionary):
				continue
			# Skip notifications (no id).
			if (not parsed.has("id") or parsed.get("id") == null) and parsed.has("method"):
				continue
			if parsed.get("id") == match_id:
				return parsed
	return {}

func _request_on(client: StreamPeerTCP, req_id: int, method: String, params: Dictionary) -> Dictionary:
	var req := JSON.stringify({
		"jsonrpc": "2.0",
		"method": method,
		"params": params,
		"id": req_id,
	})
	_send_raw(client, req)
	var resp := await _await_response(client, req_id)
	if resp.has("result"):
		return resp["result"]
	return {}
