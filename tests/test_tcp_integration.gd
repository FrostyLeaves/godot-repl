extends SceneTree

# Full end-to-end integration: spin up JsonrpcServer on a real TCP port,
# connect a StreamPeerTCP client, send actual JSONRPC requests with real
# Godot API code, and verify responses. This is the same path an external
# agent walks — addon → TCP → server → eval → response.

const TestHelper = preload("res://_test_helpers.gd")
const JsonrpcServer = preload("res://../addons/godot-repl/server/jsonrpc_server.gd")
const OutputCapture = preload("res://../addons/godot-repl/evaluator/output_capture.gd")

const PORT := 17890   # picked high to avoid collisions with real LSP / dev servers
const HOST := "127.0.0.1"

var _server: JsonrpcServer
var _client: StreamPeerTCP
var _next_req_id: int = 0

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
		print("FAIL: test_tcp_integration (%d)" % TestHelper.failures())
		quit(1)
		return
	print("PASS: test_tcp_integration")
	quit(0)

func _run() -> void:
	_server = JsonrpcServer.new(PORT, HOST, "editor", "0.2.2")
	get_root().add_child(_server)
	var err := _server.start()
	if err != OK:
		push_error("server start failed: %d" % err)
		TestHelper.assert_eq(err, OK, "server starts")
		return

	# Wait for the worker thread to enter its accept loop.
	await create_timer(0.2).timeout

	_client = StreamPeerTCP.new()
	var connect_err := _client.connect_to_host(HOST, PORT)
	if connect_err != OK:
		TestHelper.assert_eq(connect_err, OK, "client connects")
		return

	# Drive the client poll until connected.
	for i in 50:
		_client.poll()
		if _client.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			break
		await create_timer(0.05).timeout
	TestHelper.assert_eq(_client.get_status(), StreamPeerTCP.STATUS_CONNECTED, "client status=CONNECTED")

	# ─── repl.info ──────────────────────────────────────────────────────
	var info := await _request("repl.info", {})
	TestHelper.assert_eq(info.get("target", ""), "editor", "info.target")
	TestHelper.assert_match(str(info.get("godot_version", "")), "4.", "info.godot_version starts with 4.")
	TestHelper.assert_has_key(info, "endpoint", "info has endpoint")
	TestHelper.assert_eq(info["endpoint"].get("port", 0), PORT, "endpoint.port matches")

	# ─── repl.eval with real engine call ───────────────────────────────
	var ver := await _request("repl.eval", {"code": "Engine.get_version_info().string"})
	TestHelper.assert_eq(ver.get("kind", ""), "value", "version eval: kind=value")
	TestHelper.assert_match(str(ver.get("value", "")), "4.", "version eval value contains 4.")
	TestHelper.assert_has_key(ver, "call_id", "response has call_id")
	TestHelper.assert_has_key(ver, "output", "response has output")

	# ─── repl.eval with multi-statement body and Vector math ───────────
	var vec := await _request("repl.eval", {"code": "Vector2(3, 4).length()"})
	TestHelper.assert_eq(vec.get("kind", ""), "value", "vec length: kind=value")
	TestHelper.assert_true(abs(float(vec.get("value", 0)) - 5.0) < 0.01, "Vector2(3,4).length() ≈ 5.0")

	# ─── Cross-call persistence over a real connection ─────────────────
	await _request("repl.eval", {"code": "var saved_str = \"hello\""})
	var loaded := await _request("repl.eval", {"code": "saved_str"})
	TestHelper.assert_eq(loaded.get("kind", ""), "value", "second call: kind=value")
	TestHelper.assert_eq(str(loaded.get("value", "")), "hello", "saved_str persisted across TCP eval calls")

	# Compound assignment over TCP — regression test for the "Not all code
	# paths return a value" bug where `counter += N` failed to compile because
	# `_eval_N() -> Variant` lacked a return.
	await _request("repl.eval", {"code": "var counter = 0"})
	await _request("repl.eval", {"code": "counter += 5"})
	await _request("repl.eval", {"code": "counter += 7"})
	var cnt := await _request("repl.eval", {"code": "counter"})
	TestHelper.assert_eq(cnt.get("value", -1), 12, "counter += persists across TCP eval calls")

	# ─── repl.validate over the wire ───────────────────────────────────
	var vok := await _request("repl.validate", {"code": "var x = 1 + 2"})
	TestHelper.assert_eq(vok.get("kind", ""), "compile_ok", "validate ok over wire")
	var vbad := await _request("repl.validate", {"code": "var = 1"})
	TestHelper.assert_eq(vbad.get("kind", ""), "compile_error", "validate flags bad syntax")

	# ─── ProjectSettings via real socket ───────────────────────────────
	var pname := await _request("repl.eval", {"code": "ProjectSettings.get_setting(\"application/config/name\")"})
	TestHelper.assert_eq(str(pname.get("value", "")), "godot-repl-tests", "project name over wire")

	# ─── repl.reset clears session state ───────────────────────────────
	var rst := await _request("repl.reset", {})
	TestHelper.assert_eq(rst.get("kind", ""), "ok", "reset ok")
	var post_reset := await _request("repl.eval", {"code": "counter"})
	TestHelper.assert_eq(post_reset.get("kind", ""), "compile_error", "counter gone after reset")

	# ─── Unknown method → JSON-RPC error ───────────────────────────────
	var resp_str = await _send_raw('{"jsonrpc":"2.0","method":"repl.bogus","params":{},"id":99}')
	var resp = JSON.parse_string(resp_str)
	TestHelper.assert_has_key(resp, "error", "unknown method returns RPC error envelope")

	_client.disconnect_from_host()

# Buffer for partial / interleaved data from the socket.
var _read_buf: PackedByteArray = PackedByteArray()

# Send a JSONRPC request, then read NDJSON lines until we find one whose id
# matches (or whose top-level error matches an unknown method). Skip any
# repl.* notification lines (id-less, top-level "method" field) — those are
# server-pushed events, not responses.
func _request(method: String, params: Dictionary) -> Dictionary:
	_next_req_id += 1
	var my_id := _next_req_id
	var req := JSON.stringify({
		"jsonrpc": "2.0",
		"method": method,
		"params": params,
		"id": my_id,
	})
	var resp = await _send_raw_match(req, my_id)
	if not (resp is Dictionary) or not resp.has("result"):
		push_warning("[test] unexpected response: %s" % str(resp))
		return {}
	return resp["result"]

# Send a raw line and return the full parsed JSON object whose `id` field
# matches `match_id`. Skips notifications (no `id`) and lines for other ids.
func _send_raw_match(req_json: String, match_id) -> Variant:
	_client.put_data((req_json + "\n").to_utf8_buffer())
	for i in 400:  # ~20s budget
		await create_timer(0.05).timeout
		_client.poll()
		var avail := _client.get_available_bytes()
		if avail > 0:
			var got = _client.get_data(avail)
			if got is Array and got.size() >= 2:
				_read_buf.append_array(got[1])
		while true:
			var nl := _read_buf.find(0x0A)
			if nl < 0:
				break
			var line_text := _read_buf.slice(0, nl).get_string_from_utf8()
			_read_buf = _read_buf.slice(nl + 1)
			var parsed = JSON.parse_string(line_text)
			if not (parsed is Dictionary):
				continue
			# Notifications: id absent or null AND has "method".
			if (not parsed.has("id") or parsed.get("id") == null) and parsed.has("method"):
				continue
			# Response — verify id matches.
			if parsed.get("id") == match_id:
				return parsed
	return null

# Raw send used for the unknown-method case (we want to inspect the response
# regardless of whether it has result vs error).
func _send_raw(req_json: String) -> String:
	# Pre-pick an id from the JSON so we can match on it.
	var parsed = JSON.parse_string(req_json)
	var match_id = null
	if parsed is Dictionary:
		match_id = parsed.get("id", null)
	var resp = await _send_raw_match(req_json, match_id)
	if resp == null:
		return ""
	return JSON.stringify(resp)
