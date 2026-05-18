extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")

func _init() -> void:
	TestHelper.reset()
	TestHelper.assert_eq(1 + 1, 2, "trivial math")
	TestHelper.assert_true(true, "trivial bool")
	if TestHelper.failures() > 0:
		print("FAIL: test_smoke (%d failures)" % TestHelper.failures())
		quit(1)
	else:
		print("PASS: test_smoke")
		quit(0)
