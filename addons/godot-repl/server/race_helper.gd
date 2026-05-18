# Race between two signals. Returns ["a", payload_a] or ["b", payload_b]
# depending on which fires first. Disconnects the loser to avoid leaks.
extends RefCounted
class_name GodotReplRaceHelper

static func race(sig_a: Signal, sig_b: Signal) -> Array:
	var awaiter := _RaceAwaiter.new()
	awaiter.bind(sig_a, sig_b)
	return await awaiter.done

class _RaceAwaiter extends RefCounted:
	signal done(result: Array)
	var _sig_a: Signal
	var _sig_b: Signal
	var _resolved := false

	func bind(sig_a: Signal, sig_b: Signal) -> void:
		_sig_a = sig_a
		_sig_b = sig_b
		sig_a.connect(_on_a, CONNECT_ONE_SHOT)
		sig_b.connect(_on_b, CONNECT_ONE_SHOT)

	func _on_a(payload = null) -> void:
		if _resolved: return
		_resolved = true
		if _sig_b.is_connected(_on_b):
			_sig_b.disconnect(_on_b)
		done.emit(["a", payload])

	func _on_b(payload = null) -> void:
		if _resolved: return
		_resolved = true
		if _sig_a.is_connected(_on_a):
			_sig_a.disconnect(_on_a)
		done.emit(["b", payload])
