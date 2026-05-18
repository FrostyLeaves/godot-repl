extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const RaceHelper = preload("res://../addons/godot-repl/server/race_helper.gd")

class SignalEmitter extends Node:
	signal fired(payload)

func _init() -> void:
	TestHelper.reset()
	var emitter_a := SignalEmitter.new()
	var emitter_b := SignalEmitter.new()
	get_root().add_child(emitter_a)
	get_root().add_child(emitter_b)
	_run_tests(emitter_a, emitter_b)

func _run_tests(ea, eb) -> void:
	# Test a-wins: emit a immediately, b after several frames.
	ea.fired.emit.call_deferred("from_a")
	var result = await RaceHelper.race(ea.fired, eb.fired)
	TestHelper.assert_eq(result[0], "a", "a wins")
	TestHelper.assert_eq(result[1], "from_a", "a payload")

	# Test b-wins: emit b immediately, a after several frames.
	eb.fired.emit.call_deferred("from_b")
	result = await RaceHelper.race(ea.fired, eb.fired)
	TestHelper.assert_eq(result[0], "b", "b wins")
	TestHelper.assert_eq(result[1], "from_b", "b payload")

	if TestHelper.failures() > 0:
		print("FAIL: test_race_helper (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_race_helper")
	quit(0)
