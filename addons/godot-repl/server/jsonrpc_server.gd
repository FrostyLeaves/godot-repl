# TCP JSONRPC server. Worker thread does socket I/O; main thread does eval.
# Cross-thread inbox queue via Mutex.
extends Node
class_name GodotReplJsonrpcServer

const Connection = preload("connection.gd")
const MethodRegistry = preload("method_registry.gd")
const OutputCapture = preload("../evaluator/output_capture.gd")

const MAX_CLIENTS := 8
const POLL_INTERVAL_MS := 50

var port: int
var host: String
var target: String
var addon_version: String
var rpc: JSONRPC
var registry: MethodRegistry

var _tcp_server: TCPServer
var _thread: Thread
var _thread_running := false
var _peers: Array = []                # [{conn: Connection, peer: StreamPeerTCP}]
var _peers_mutex: Mutex
var _inbox: Array = []                # [{peer_idx: int, line: String}]
var _inbox_mutex: Mutex
var _outbox: Array = []               # [{peer_idx: int, json_str: String}]
var _outbox_mutex: Mutex

func _init(p_port: int, p_host: String, p_target: String, p_addon_version: String) -> void:
	port = p_port
	host = p_host
	target = p_target
	addon_version = p_addon_version
	rpc = JSONRPC.new()
	registry = MethodRegistry.new(rpc, addon_version, target)
	registry.register_all()
	_peers_mutex = Mutex.new()
	_inbox_mutex = Mutex.new()
	_outbox_mutex = Mutex.new()

func start() -> Error:
	_tcp_server = TCPServer.new()
	var err := _tcp_server.listen(port, host)
	if err != OK:
		return err
	registry.set_endpoint(host, port)
	# Subscribe to OutputCapture so engine warnings/errors fired outside any
	# in-flight eval reach connected clients as repl.log notifications.
	var capture := OutputCapture.get_instance()
	if capture != null:
		capture.register_broadcaster(_on_capture_broadcast)
	_thread_running = true
	_thread = Thread.new()
	_thread.start(_thread_loop)
	set_process(true)
	return OK

func stop() -> void:
	# Notify clients before tearing down the socket. flush_writes runs on the
	# worker thread; we set a short grace window so the line clears the OS
	# buffer.
	broadcast_notification("repl.shutdown", {"reason": "server stop"})
	_force_flush_outbox()
	_thread_running = false
	if _thread and _thread.is_started():
		_thread.wait_to_finish()
	if _tcp_server:
		_tcp_server.stop()
		_tcp_server = null
	_peers_mutex.lock()
	_peers.clear()
	_peers_mutex.unlock()
	var capture := OutputCapture.get_instance()
	if capture != null:
		capture.unregister_broadcaster(_on_capture_broadcast)

# Public: queue a notification to every currently-connected peer.
func broadcast_notification(method: String, params) -> void:
	var notif := JSON.stringify({
		"jsonrpc": "2.0",
		"method": method,
		"params": params,
	})
	_peers_mutex.lock()
	var n := _peers.size()
	_peers_mutex.unlock()
	if n == 0:
		return
	_outbox_mutex.lock()
	for i in n:
		_outbox.append({"peer_idx": i, "json_str": notif})
	_outbox_mutex.unlock()

# Adapter so OutputCapture can broadcast log lines as repl.log notifications.
func _on_capture_broadcast(method: String, params) -> void:
	broadcast_notification(method, params)

# Synchronous best-effort flush before stop() blocks. Lock peers, write each
# pending outbox entry, clear. This runs on the main thread; the worker
# thread is still alive and may also be writing, but the mutexes serialize.
func _force_flush_outbox() -> void:
	_outbox_mutex.lock()
	var to_send := _outbox.duplicate()
	_outbox.clear()
	_outbox_mutex.unlock()
	if to_send.is_empty():
		return
	_peers_mutex.lock()
	for msg in to_send:
		var idx: int = msg["peer_idx"]
		if idx < _peers.size():
			var c: Connection = _peers[idx]["conn"]
			c.send(msg["json_str"])
			c.flush_writes()
	_peers_mutex.unlock()

# Worker thread: accept + read + write.
func _thread_loop() -> void:
	while _thread_running:
		# Accept new connections.
		if _tcp_server != null and _tcp_server.is_connection_available():
			var peer := _tcp_server.take_connection()
			_peers_mutex.lock()
			if _peers.size() < MAX_CLIENTS:
				_peers.append({"conn": Connection.new(peer), "peer": peer})
			else:
				peer.disconnect_from_host()
			_peers_mutex.unlock()

		# Poll existing peers: read incoming, flush outgoing.
		_peers_mutex.lock()
		var to_remove: Array = []
		for i in _peers.size():
			var entry: Dictionary = _peers[i]
			var conn: Connection = entry["conn"]
			var peer: StreamPeerTCP = entry["peer"]
			peer.poll()  # critical: drive TCP state machine
			if not conn.is_open():
				to_remove.append(i)
				continue
			var lines := conn.poll()
			for line in lines:
				_inbox_mutex.lock()
				_inbox.append({"peer_idx": i, "line": line})
				_inbox_mutex.unlock()
			conn.flush_writes()

		# Drain outbox: route pending sends to their peer.
		_outbox_mutex.lock()
		var to_send := _outbox.duplicate()
		_outbox.clear()
		_outbox_mutex.unlock()
		for msg in to_send:
			var idx: int = msg["peer_idx"]
			if idx < _peers.size():
				var c: Connection = _peers[idx]["conn"]
				c.send(msg["json_str"])
				c.flush_writes()

		# Remove closed peers (reverse to preserve indices).
		to_remove.reverse()
		for idx in to_remove:
			_peers.remove_at(idx)
		_peers_mutex.unlock()

		OS.delay_msec(POLL_INTERVAL_MS)

# Main thread: drain inbox, dispatch (may be async), queue outbox.
func _process(_delta: float) -> void:
	var batch: Array
	_inbox_mutex.lock()
	batch = _inbox.duplicate()
	_inbox.clear()
	_inbox_mutex.unlock()

	for msg in batch:
		_dispatch_async(msg["peer_idx"], msg["line"])

func _dispatch_async(peer_idx: int, line: String) -> void:
	var parsed = JSON.parse_string(line)
	# JSON-RPC 2.0 batch: an Array of requests, each handled sequentially,
	# responses collected and sent back as an Array (omitting any pure
	# notifications inside the batch).
	if parsed is Array:
		await _dispatch_batch(peer_idx, parsed)
		return
	if not (parsed is Dictionary):
		_send_to_peer(peer_idx, JSON.stringify({
			"jsonrpc": "2.0",
			"error": {"code": JSONRPC.PARSE_ERROR, "message": "parse error"},
			"id": null,
		}))
		return
	var response = await _dispatch_single(peer_idx, parsed)
	if response != null:
		_send_to_peer(peer_idx, JSON.stringify(response))

func _dispatch_batch(peer_idx: int, batch: Array) -> void:
	if batch.is_empty():
		_send_to_peer(peer_idx, JSON.stringify({
			"jsonrpc": "2.0",
			"error": {"code": JSONRPC.INVALID_REQUEST, "message": "empty batch"},
			"id": null,
		}))
		return
	var responses: Array = []
	for item in batch:
		if not (item is Dictionary):
			responses.append({
				"jsonrpc": "2.0",
				"error": {"code": JSONRPC.INVALID_REQUEST, "message": "batch item not an object"},
				"id": null,
			})
			continue
		var r = await _dispatch_single(peer_idx, item)
		if r != null:
			responses.append(r)
	# Spec: if a batch is entirely notifications, return nothing.
	if responses.size() > 0:
		_send_to_peer(peer_idx, JSON.stringify(responses))

# Returns the response Dictionary, or null if the request was a notification
# (no `id` field — per JSON-RPC 2.0 spec the server must not respond).
func _dispatch_single(peer_idx: int, parsed: Dictionary) -> Variant:
	var method: String = parsed.get("method", "")
	var params = parsed.get("params", {})
	if not (params is Dictionary):
		params = {}
	var has_id := parsed.has("id")
	var req_id = parsed.get("id", null)
	var is_notification := not has_id

	var callable: Callable = registry.methods_callable(method)
	if not callable.is_valid():
		if is_notification:
			return null
		return {
			"jsonrpc": "2.0",
			"error": {"code": JSONRPC.METHOD_NOT_FOUND, "message": "method not found"},
			"id": req_id,
		}

	# Inject a notification-sender into params so repl.eval can stream print()
	# output back to this peer as repl.output notifications. Captures peer_idx.
	params["_send_notification"] = func(notif_params: Dictionary) -> void:
		var notif := JSON.stringify({
			"jsonrpc": "2.0",
			"method": "repl.output",
			"params": notif_params,
		})
		_outbox_mutex.lock()
		_outbox.append({"peer_idx": peer_idx, "json_str": notif})
		_outbox_mutex.unlock()

	# Godot 4.x demands `await` be attached directly to the call expression
	# when the callable's underlying function is async. await on a non-Signal
	# sync return passes the value through unchanged.
	var result = await callable.call(params)
	if is_notification:
		return null
	return {"jsonrpc": "2.0", "result": result, "id": req_id}

func _send_to_peer(peer_idx: int, json_str: String) -> void:
	_outbox_mutex.lock()
	_outbox.append({"peer_idx": peer_idx, "json_str": json_str})
	_outbox_mutex.unlock()
