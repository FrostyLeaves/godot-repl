extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const SourceBuilder = preload("res://../addons/godot-repl/evaluator/source_builder.gd")

func _init() -> void:
	TestHelper.reset()
	test_classify_single_var()
	test_classify_indented_var_is_body()
	test_classify_func_block_with_body()
	test_classify_class_block_with_body()
	test_auto_return_simple_expression()
	test_auto_return_skips_assignment()
	test_auto_return_skips_var_declaration()
	test_auto_return_skips_compound_assignment()
	test_auto_return_handles_call_expression()
	test_auto_return_skips_trailing_comment_line()
	test_assemble_full_script()
	test_extract_var_names()
	if TestHelper.failures() > 0:
		print("FAIL: test_source_builder (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_source_builder")
	quit(0)

func test_classify_single_var() -> void:
	var r = SourceBuilder.classify("var x = 5")
	TestHelper.assert_eq(r.declarations.size(), 1, "decl count")
	TestHelper.assert_eq(r.declarations[0], "var x = 5", "decl text")
	TestHelper.assert_eq(r.body.size(), 0, "body empty")

func test_classify_indented_var_is_body() -> void:
	var r = SourceBuilder.classify("    var x = 5")
	TestHelper.assert_eq(r.declarations.size(), 0, "no decls")
	TestHelper.assert_eq(r.body.size(), 1, "one body line")

func test_classify_func_block_with_body() -> void:
	var src = "func helper(a):\n    return a * 2\nhelper(3)"
	var r = SourceBuilder.classify(src)
	TestHelper.assert_eq(r.declarations.size(), 2, "two decl lines")
	TestHelper.assert_eq(r.body.size(), 1, "one body line")
	TestHelper.assert_eq(r.body[0], "helper(3)", "body content")

func test_classify_class_block_with_body() -> void:
	var src = "class Tool:\n    var n = 42\nTool.new()"
	var r = SourceBuilder.classify(src)
	TestHelper.assert_eq(r.declarations.size(), 2, "two decl lines")
	TestHelper.assert_eq(r.body.size(), 1, "one body line")

func test_auto_return_simple_expression() -> void:
	var body = PackedStringArray(["1 + 2"])
	var r = SourceBuilder.apply_auto_return(body)
	TestHelper.assert_eq(r[0], "return 1 + 2", "auto-return simple")

func test_auto_return_skips_assignment() -> void:
	var body = PackedStringArray(["x = 5"])
	var r = SourceBuilder.apply_auto_return(body)
	TestHelper.assert_eq(r[0], "x = 5", "no return on assignment")

func test_auto_return_skips_var_declaration() -> void:
	var body = PackedStringArray(["var x = 5"])
	var r = SourceBuilder.apply_auto_return(body)
	TestHelper.assert_eq(r[0], "var x = 5", "no return on var")

func test_auto_return_skips_compound_assignment() -> void:
	var body = PackedStringArray(["x += 1"])
	var r = SourceBuilder.apply_auto_return(body)
	TestHelper.assert_eq(r[0], "x += 1", "no return on +=")

func test_auto_return_handles_call_expression() -> void:
	var body = PackedStringArray(["helper(3)"])
	var r = SourceBuilder.apply_auto_return(body)
	TestHelper.assert_eq(r[0], "return helper(3)", "auto-return call")

func test_auto_return_skips_trailing_comment_line() -> void:
	var body = PackedStringArray(["helper(3)", "# trailing"])
	var r = SourceBuilder.apply_auto_return(body)
	TestHelper.assert_eq(r[0], "return helper(3)", "auto-return before comment")
	TestHelper.assert_eq(r[1], "# trailing", "comment preserved")

func test_assemble_full_script() -> void:
	var decls = PackedStringArray(["var x: int = 5"])
	var body  = PackedStringArray(["return x * 2"])
	var src = SourceBuilder.assemble(decls, body, "_eval_1")
	TestHelper.assert_match(src, "extends RefCounted", "extends header")
	TestHelper.assert_match(src, "var x: int = 5", "decl present")
	TestHelper.assert_match(src, "func _eval_1() -> Variant:", "method signature")
	TestHelper.assert_match(src, "return x * 2", "body present")

func test_extract_var_names() -> void:
	var decls = PackedStringArray([
		"var x = 5",
		"var y: int = 10",
		"var z := 3.14",
		"const C = 100",
		"func f(): pass",
	])
	var names = SourceBuilder.extract_declared_var_names(decls)
	TestHelper.assert_eq(names.size(), 3, "three var names")
	TestHelper.assert_true(names.has("x"), "has x")
	TestHelper.assert_true(names.has("y"), "has y")
	TestHelper.assert_true(names.has("z"), "has z")
