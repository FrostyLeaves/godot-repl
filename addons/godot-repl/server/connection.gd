# NDJSON framing over a StreamPeer. Reads bytes available, accumulates in a
# buffer, returns complete lines (terminated by \n). Writes append a \n and
# queue bytes for batched flushing.
extends RefCounted
class_name GodotReplConnection

const _NEWLINE_BYTE := 0x0A  # '\n'

var _peer: StreamPeer
var _read_buffer: PackedByteArray = PackedByteArray()
var _write_buffer: PackedByteArray = PackedByteArray()

func _init(peer: StreamPeer) -> void:
	_peer = peer

func poll() -> Array[String]:
	# StreamPeerTCP: get_available_bytes returns count waiting.
	# StreamPeerBuffer (tests): get_available_bytes returns size - position.
	# Both should be handled.
	var available := _peer.get_available_bytes()
	if available > 0:
		var got = _peer.get_data(available)
		# get_data returns [error_code, PackedByteArray]
		if got is Array and got.size() >= 2 and got[0] == OK:
			_read_buffer.append_array(got[1])
	return _extract_lines()

func _extract_lines() -> Array[String]:
	var lines: Array[String] = []
	while true:
		var idx := _read_buffer.find(_NEWLINE_BYTE)
		if idx < 0:
			break
		var line_bytes := _read_buffer.slice(0, idx)
		var line := line_bytes.get_string_from_utf8()
		# Strip trailing \r if present (CRLF tolerance).
		if line.ends_with("\r"):
			line = line.substr(0, line.length() - 1)
		lines.append(line)
		_read_buffer = _read_buffer.slice(idx + 1)
	return lines

func send(json_str: String) -> void:
	var bytes := (json_str + "\n").to_utf8_buffer()
	_write_buffer.append_array(bytes)

func flush_writes() -> int:
	# Non-blocking partial write. StreamPeerTCP.put_data() blocks the calling
	# thread until every byte is sent — which means our worker thread (holding
	# _peers_mutex) would freeze whenever a client's recv window fills up,
	# starving the main thread's _process() too. put_partial_data() instead
	# returns [error, bytes_sent] and we re-queue the remainder for the next
	# poll cycle.
	if _write_buffer.size() == 0:
		return 0
	var got = _peer.put_partial_data(_write_buffer)
	if not (got is Array and got.size() >= 2):
		# Unexpected return shape — fall back to draining the buffer so we
		# don't spin forever on a degenerate peer.
		_write_buffer = PackedByteArray()
		return 0
	var err: int = got[0]
	var sent: int = got[1]
	if err != OK:
		# Hard write error (peer disconnected mid-send, etc.). Drop the buffer
		# and let is_open() flag the peer for removal on the next iteration.
		_write_buffer = PackedByteArray()
		return 0
	if sent >= _write_buffer.size():
		_write_buffer = PackedByteArray()
	elif sent > 0:
		_write_buffer = _write_buffer.slice(sent)
	# else: nothing sent (ERR_BUSY surfaced as [OK, 0]); retry next tick.
	return sent

func is_open() -> bool:
	if _peer is StreamPeerTCP:
		return (_peer as StreamPeerTCP).get_status() == StreamPeerTCP.STATUS_CONNECTED
	return true  # StreamPeerBuffer & other peers: "always open" for tests
