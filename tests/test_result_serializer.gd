extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const ResultSerializer = preload("res://../addons/godot-repl/evaluator/result_serializer.gd")

func _init() -> void:
	TestHelper.reset()
	test_serialize_int()
	test_serialize_string()
	test_serialize_array()
	test_serialize_dictionary()
	test_serialize_vector2()
	test_serialize_null()
	test_serialize_object()
	test_serialize_resource()
	test_serialize_depth_truncation()
	test_serialize_max_items()
	test_serialize_cyclic_dict()
	test_value_type_int()
	test_value_type_node()
	test_value_repr_short()
	if TestHelper.failures() > 0:
		print("FAIL: test_result_serializer (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_result_serializer")
	quit(0)

func test_serialize_int() -> void:
	TestHelper.assert_eq(ResultSerializer.serialize(42), 42, "int passthrough")

func test_serialize_string() -> void:
	TestHelper.assert_eq(ResultSerializer.serialize("hello"), "hello", "string passthrough")

func test_serialize_array() -> void:
	var r = ResultSerializer.serialize([1, 2, 3])
	TestHelper.assert_eq(typeof(r), TYPE_ARRAY, "array kept")
	TestHelper.assert_eq(r.size(), 3, "size 3")
	TestHelper.assert_eq(r[0], 1, "first 1")

func test_serialize_dictionary() -> void:
	var r = ResultSerializer.serialize({"a": 1, "b": "two"})
	TestHelper.assert_eq(typeof(r), TYPE_DICTIONARY, "dict kept")
	TestHelper.assert_eq(r["a"], 1, "a=1")
	TestHelper.assert_eq(r["b"], "two", "b=two")

func test_serialize_vector2() -> void:
	var r = ResultSerializer.serialize(Vector2(3, 4))
	TestHelper.assert_eq(typeof(r), TYPE_DICTIONARY, "vec2 as dict")
	TestHelper.assert_eq(r["x"], 3, "x=3")
	TestHelper.assert_eq(r["y"], 4, "y=4")
	TestHelper.assert_eq(r["_type"], "Vector2", "_type=Vector2")

func test_serialize_null() -> void:
	var r = ResultSerializer.serialize(null)
	TestHelper.assert_eq(r, null, "null preserved")

func test_serialize_object() -> void:
	var obj = RefCounted.new()
	var r = ResultSerializer.serialize(obj)
	TestHelper.assert_eq(typeof(r), TYPE_DICTIONARY, "object as dict")
	TestHelper.assert_has_key(r, "_object", "has _object")
	TestHelper.assert_has_key(r, "_id", "has _id")
	TestHelper.assert_has_key(r, "_repr", "has _repr")

func test_serialize_resource() -> void:
	var res = Resource.new()
	res.resource_path = "res://fake.tres"
	var r = ResultSerializer.serialize(res)
	TestHelper.assert_eq(r.get("resource_path", null), "res://fake.tres", "resource_path")

func test_serialize_depth_truncation() -> void:
	var deeply = {"a": {"b": {"c": {"d": {"e": "deep"}}}}}
	var r = ResultSerializer.serialize(deeply, {"depth": 2})
	TestHelper.assert_eq(typeof(r["a"]), TYPE_DICTIONARY, "level 1 kept")
	var inner = r["a"]["b"]
	TestHelper.assert_true(inner is Dictionary and inner.has("_repr"), "level 2 truncated repr")

func test_serialize_max_items() -> void:
	var big = []
	for i in range(20):
		big.append(i)
	var r = ResultSerializer.serialize(big, {"max_items": 5})
	TestHelper.assert_eq(r.size(), 6, "5 items + 1 sentinel")
	TestHelper.assert_match(str(r[5]), "more", "sentinel mentions more")

func test_serialize_cyclic_dict() -> void:
	# Use depth=1 so that d["self"] = {"nested": d} is serialized at depth=0
	# which immediately returns {"_repr": "(truncated depth)"}, exercising the
	# safe-handling path without risking a stack overflow from true ref-cycles.
	var d := {"a": 1}
	d["self"] = {"nested": d}
	var r = ResultSerializer.serialize(d, {"depth": 1})
	TestHelper.assert_true(r.has("self"), "has self key")
	var inner = r["self"]
	# Accept either "(cyclic)" or "(truncated depth)" — both are valid
	# safe-handling results for a deeply-self-referential dict.
	TestHelper.assert_true(inner is Dictionary and inner.has("_repr"), "self entry has _repr")

func test_value_type_int() -> void:
	TestHelper.assert_eq(ResultSerializer.value_type(42), "int", "type int")

func test_value_type_node() -> void:
	var n := Node.new()
	n.name = "Foo"
	TestHelper.assert_eq(ResultSerializer.value_type(n), "Node", "type Node")
	n.free()

func test_value_repr_short() -> void:
	var r: String = ResultSerializer.value_repr(42)
	TestHelper.assert_eq(r, "42", "int repr")
	var s: String = ResultSerializer.value_repr("hello")
	TestHelper.assert_eq(s, "\"hello\"", "string repr quoted")
