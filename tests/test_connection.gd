extends SceneTree

const TestHelper = preload("res://_test_helpers.gd")
const Connection = preload("res://../addons/godot-repl/server/connection.gd")

func _init() -> void:
	TestHelper.reset()
	test_send_one_line()
	test_receive_one_complete_line()
	test_receive_partial_then_complete()
	test_receive_multiple_lines()
	if TestHelper.failures() > 0:
		print("FAIL: test_connection (%d)" % TestHelper.failures())
		quit(1)
	print("PASS: test_connection")
	quit(0)

func test_send_one_line() -> void:
	var buf := StreamPeerBuffer.new()
	var c = Connection.new(buf)
	c.send('{"hi":1}')
	c.flush_writes()
	buf.seek(0)
	var got := buf.get_string(buf.get_size())
	TestHelper.assert_eq(got, '{"hi":1}\n', "newline appended")

func test_receive_one_complete_line() -> void:
	var buf := StreamPeerBuffer.new()
	buf.put_data('{"x":1}\n'.to_utf8_buffer())
	buf.seek(0)
	var c = Connection.new(buf)
	var lines := c.poll()
	TestHelper.assert_eq(lines.size(), 1, "one line")
	TestHelper.assert_eq(lines[0], '{"x":1}', "line content")

func test_receive_partial_then_complete() -> void:
	var buf := StreamPeerBuffer.new()
	buf.put_data('{"x":'.to_utf8_buffer())
	buf.seek(0)
	var c = Connection.new(buf)
	var lines1 := c.poll()
	TestHelper.assert_eq(lines1.size(), 0, "no complete line yet")
	var end_pos := buf.get_size()
	buf.seek(end_pos)
	buf.put_data('1}\n'.to_utf8_buffer())
	buf.seek(end_pos)
	var lines2 := c.poll()
	TestHelper.assert_eq(lines2.size(), 1, "now one line")
	TestHelper.assert_eq(lines2[0], '{"x":1}', "joined content")

func test_receive_multiple_lines() -> void:
	var buf := StreamPeerBuffer.new()
	buf.put_data('{"a":1}\n{"b":2}\n'.to_utf8_buffer())
	buf.seek(0)
	var c = Connection.new(buf)
	var lines := c.poll()
	TestHelper.assert_eq(lines.size(), 2, "two lines")
	TestHelper.assert_eq(lines[0], '{"a":1}', "first")
	TestHelper.assert_eq(lines[1], '{"b":2}', "second")
