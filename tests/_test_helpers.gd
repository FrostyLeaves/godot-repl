extends Node
class_name TestHelper

static var _failures: int = 0

static func reset() -> void:
	_failures = 0

static func failures() -> int:
	return _failures

static func assert_eq(actual, expected, label: String) -> bool:
	if actual == expected:
		return true
	_failures += 1
	push_error("[FAIL %s] expected=%s got=%s" % [label, str(expected), str(actual)])
	return false

static func assert_true(cond: bool, label: String) -> bool:
	if cond:
		return true
	_failures += 1
	push_error("[FAIL %s] expected true" % label)
	return false

static func assert_match(haystack: String, needle: String, label: String) -> bool:
	if haystack.contains(needle):
		return true
	_failures += 1
	push_error("[FAIL %s] expected '%s' to contain '%s'" % [label, haystack, needle])
	return false

static func assert_has_key(d: Dictionary, key, label: String) -> bool:
	if d.has(key):
		return true
	_failures += 1
	push_error("[FAIL %s] expected key '%s' in %s" % [label, str(key), str(d)])
	return false
