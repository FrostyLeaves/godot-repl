extends Node

const JsonrpcServer = preload("../server/jsonrpc_server.gd")
const EndpointWriter = preload("../endpoint_writer.gd")
const OutputCapture = preload("../evaluator/output_capture.gd")

const ADDON_VERSION := "0.0.1"
const DEFAULT_PORT := 6011
const MAX_PORT := 6021

var _server: JsonrpcServer
var _endpoint_writer: EndpointWriter
var _bound_port: int = -1

func _ready() -> void:
	OutputCapture.install(OutputCapture)
	var project_root := ProjectSettings.globalize_path("res://")
	_endpoint_writer = EndpointWriter.new(project_root)

	for p in range(DEFAULT_PORT, MAX_PORT + 1):
		_server = JsonrpcServer.new(p, "127.0.0.1", "runtime", ADDON_VERSION)
		add_child(_server)
		var err := _server.start()
		if err == OK:
			_bound_port = p
			break
		remove_child(_server)
		_server.queue_free()
		_server = null

	if _bound_port < 0:
		push_error("[godot-repl] runtime: could not bind any port in [%d, %d]" % [DEFAULT_PORT, MAX_PORT])
		return

	_endpoint_writer.set_endpoint("runtime", "127.0.0.1", _bound_port)
	print("[godot-repl] runtime endpoint listening on 127.0.0.1:%d" % _bound_port)

func _exit_tree() -> void:
	if _endpoint_writer:
		_endpoint_writer.clear_endpoint("runtime")
	if _server:
		_server.stop()
	OutputCapture.uninstall()
