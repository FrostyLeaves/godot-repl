# JSONRPC Methods

All methods use JSONRPC 2.0 over a persistent TCP connection. Frame: NDJSON — one UTF-8 JSON object per line, terminated by `\n`. Send a request, read responses in a loop until you get one with the matching `id`. The server dispatches on the main thread; `await` inside user code is fully supported.

## Wire format

### Request

```json
{"jsonrpc": "2.0", "method": "<method>", "params": {<params>}, "id": <id>}
```

- `id` — any JSON value (int recommended). If omitted, the request is a notification per JSON-RPC 2.0 and the server sends no response.
- `params` — always a JSON object. Missing keys use defaults.

### Successful response

```json
{"jsonrpc": "2.0", "id": <id>, "result": {<result object>}}
```

### Error response (RPC-layer only)

```json
{"jsonrpc": "2.0", "id": <id>, "error": {"code": <int>, "message": "<string>"}}
```

RPC errors are reserved for protocol failures. User code errors (`compile_error`, `runtime_error`) always return in `result`, never in `error`.

### Batch

A JSON array of request objects on one line. Server replies with a JSON array of responses (omitting notifications). This implementation processes batch items sequentially and preserves order, but the JSON-RPC 2.0 spec leaves order unspecified — robust clients match by `id`.

---

## repl.eval

Evaluate GDScript in a named session. The session remembers top-level declarations (`var`, `const`, `func`, `class`, `signal`, `enum`, `static`) across calls. The last expression auto-returns if it isn't a statement.

### Params

| Field | Type | Default | Description |
|---|---|---|---|
| `code` | String | required | GDScript source |
| `session` | String | `"default"` | Session id |
| `timeout_ms` | int | `60000` | Max wall time before timeout. `0` or negative means no timeout (cancel-only). |
| `serialize` | Dict | `{}` | Tweak result serialization: `{"depth": int, "max_items": int, "max_string_len": int}`. Defaults `depth=3`, `max_items=100`, `max_string_len=200`. Pass `max_string_len: 999999` if you're returning large strings (e.g. raw `.tscn` text) and need the full content. |

### Response result (success)

```json
{
  "kind": "value",
  "value": <JSON-serialized return value>,
  "value_type": "<GDScript type name>",
  "value_repr": "<short human-readable string>",
  "took_ms": <int>,
  "call_id": <int>,
  "output": [{"line": "...", "stream": "stdout"|"stderr"}, ...]
}
```

`call_id` is the server-internal handle for this eval — pass it as `params.id` to `repl.cancel`. **Not** the JSONRPC request `id`.

`output` is the buffered list of `print()` / `printerr()` / `push_error()` / `push_warning()` lines emitted during this eval. Every line also fires as a `repl.output` notification on the same connection in real time (stream is `"stdout"` for `print()`, `"stderr"` for the rest).

`value` serialization (from `result_serializer.gd`):
- `null`, `bool`, `int`, `float`, `String`, `StringName` — native JSON
- `Array`, `Dictionary` — recursive, capped at 100 items per level, depth 3
- `Vector2/2i/3/3i` — `{"_type": "Vector2", "x": ..., "y": ...}`
- `Color` — `{"_type": "Color", "r": ..., "g": ..., "b": ..., "a": ...}`
- `Object` / `Resource` — `{"_object": "<ClassName>", "_id": <id>, "_repr": "...", "resource_path": "..."}`
- Other built-in types — `{"_type": "...", "_repr": "<var_to_str>"}`

### Response result (failure kinds)

```json
{
  "kind": "compile_error",
  "message": "<file (line N): parser/analyzer/compiler text>\n<...>",
  "line": <int or -1>,            // raw line in the server's synthesized script
  "user_line": <int or -1>,       // mapped back to YOUR input; -1 if in preamble
  "diagnostics": [{"function": "...", "file": "<repl-synth>", "line": <int>, "user_line": <int>, "message": "..."}, ...],
  "call_id": <int>,
  "output": [...]
}
{"kind": "runtime_error", "message": "...", "stack": [], "call_id": <int>, "output": [...]}
{"kind": "timeout", "timeout_ms": <int>, "call_id": <int>, "output": [...]}
{"kind": "cancelled", "call_id": <int>, "output": [...]}
```

**`compile_error.message`** contains the parser/analyzer/compiler diagnostic text, one diagnostic per line, formatted as `<repl-synth> (line N): message` where `N` is your input's line number (1-indexed, counting both declaration lines and body lines as you typed them).

The server wraps your code in a synthesized GDScript class (an `extends RefCounted` shell + `func _eval_K(): ...` body). Engine errors arrive with line numbers in that synthesized script. The server maps them back for you via the `user_line` field. If `user_line` is `-1`, the error landed in synthesized preamble (`extends` declaration, blank lines, or the synthesized func header) — that means the engine flagged something at the boundary, not in your input.

**Note:** `user_line` is approximate within the body. The server may inject 1-2 prefix lines (re-assignments for top-level `var X = INITIAL`) before your body to keep hot-reload semantics correct, so a body error could be reported 1-2 lines off from where you'd count it.

Examples (your input on the left, what `message` looks like on the right):

| Your input | `message` |
|---|---|
| `var x = (1 +` (one body line) | `<repl-synth> (line 1): Parse Error: Expected closing ')'.` |
| `func bad: return 1` (one decl line) | `<repl-synth> (line 1): Parse Error: Expected '(' after function name.` |
| Multi-error reload | `<repl-synth> (line 1): ...\n<repl-synth> (line 3): ...` |

The `<repl-synth>` prefix makes it explicit that the line numbers belong to the server's wrapped script, not a file on your disk.

(Historical note: pre-fix this was always the literal string `"reload error"` with `line: -1` and no `diagnostics` field. The data was already flowing through the engine logger chain into `OutputCapture` — we just weren't extracting it. A subsequent fix corrected `OutputCapture._log_error` to capture the `p_code` parameter where the actual diagnostic text lives, and another fix added the `user_line` mapping.)

**Known engine-API limitation:** `runtime_error.stack` is always `[]`. The engine reports the error site in `message` but the GDScript VM doesn't expose the full call stack at script-level error time (only the debugger gets the stack walker).

### Examples

```
-> {"jsonrpc":"2.0","method":"repl.eval","params":{"code":"2 + 2"},"id":1}
<- {"jsonrpc":"2.0","id":1,"result":{"kind":"value","value":4,"value_type":"int","value_repr":"4","took_ms":1,"call_id":1,"output":[]}}

-> {"jsonrpc":"2.0","method":"repl.eval","params":{"code":"func double(n): return n * 2"},"id":2}
<- {"jsonrpc":"2.0","id":2,"result":{"kind":"value","value":null,...}}

-> {"jsonrpc":"2.0","method":"repl.eval","params":{"code":"double(7)"},"id":3}
<- {"jsonrpc":"2.0","id":3,"result":{"kind":"value","value":14,...}}

-> {"jsonrpc":"2.0","method":"repl.eval","params":{"code":"await get_tree().create_timer(0.5).timeout\nreturn \"done\""},"id":4}
<- {"jsonrpc":"2.0","id":4,"result":{"kind":"value","value":"done","took_ms":502,...}}
```

---

## repl.validate

Compile-check without executing. No side effects. No session state mutation.

### Params

| Field | Type | Default | Description |
|---|---|---|---|
| `code` | String | required | GDScript source |
| `session` | String | `"default"` | Resolves existing declarations during compile |

### Response

```json
{"kind": "compile_ok"}
{"kind": "compile_error", "message": "<...>", "line": <int or -1>}
```

---

## repl.reset

Clear all accumulated declarations in a session.

### Params

| Field | Type | Default |
|---|---|---|
| `session` | String | `"default"` |

### Response

```json
{"kind": "ok", "cleared_declarations": <int>}
```

---

## repl.cancel

Stop the server from waiting on a currently in-flight `repl.eval`. The server abandons the wait and responds to the eval request with `{"kind": "cancelled"}`.

**The user's GDScript coroutine continues executing in the background** — Godot has no coroutine abort API. Cancel only affects what the server reports back.

### Params

| Field | Type | Description |
|---|---|---|
| `id` | int | The `call_id` from a `repl.eval` response. **Not** the JSONRPC `id`. |

### Response

```json
{"kind": "ok", "was_running": true}
{"kind": "ok", "was_running": false}
```

Cancel needs a **separate concurrent connection** — the connection that issued the eval is blocked waiting for that eval's response. See `raw-client.md`.

---

## repl.list_sessions

List active sessions with declaration counts.

### Response

```json
{
  "sessions": [
    {"id": "default", "declarations": 3},
    {"id": "exploration", "declarations": 0}
  ]
}
```

---

## repl.info

Server metadata.

### Response

```json
{
  "godot_version": "4.6.stable",
  "addon_version": "0.0.1",
  "target": "editor",
  "endpoint": {"host": "127.0.0.1", "port": 6010},
  "session_count": 1,
  "uptime_ms": 12345,
  "capabilities": ["eval", "validate", "reset", "cancel", "list_sessions", "info", "output_stream"]
}
```

`target` is `"editor"` or `"runtime"`. `endpoint.port` is the actual port this server is bound to; the addon picks the lowest free port from `6010..6020` (editor) or `6011..6021` (runtime), so if multiple editor instances are running you'll see ports other than the default 6010. Always read `<project>/.godot/repl_endpoint.json` for the current value. `capabilities` reflects what this server supports; `"output_stream"` indicates `repl.output` notifications stream in real time.

---

## repl.abilities

Tier 1 of `godot-agent-*` ability discovery. Cheap; the agent calls this once at session start to see what's registered. See `references/abilities.md`.

### Response

```json
{
  "abilities": [
    {"name": "godot-agent-vision", "description": "screen capture / OCR", "version": "1.0"}
  ]
}
```

---

## repl.get_ability

Tier 2. Returns the full manifest including the markdown `doc` field that documents the ability's GDScript surface.

### Params

| Field | Type | Description |
|---|---|---|
| `name` | String | Ability name from `repl.abilities` |

### Response (success)

```json
{
  "name": "godot-agent-vision",
  "description": "screen capture / OCR",
  "version": "1.0",
  "doc": "# godot-agent-vision\n\nProvides...\n\n## API\n\n- Vision.capture_screen() -> Image\n..."
}
```

### Response (lookup failure)

```json
{"error": "ability '<name>' not found"}
```

---

## Server-pushed notifications

JSON-RPC notifications (no `id`) sent by the server. Clients ignore them by default; clients that subscribe get richer real-time information.

### repl.output

Fires during an eval whenever user code calls `print()` / `print_rich()` / `push_warning()` / `push_error()`. Routed to the connection that issued the eval.

```json
{"jsonrpc":"2.0","method":"repl.output","params":{
  "session":"<sid>",
  "call_id":<int>,
  "line":"<text>",
  "stream":"stdout"|"stderr"
}}
```

### repl.log

`push_error` / `push_warning` lines (and `printerr()` lines) that fire **outside any in-flight eval**. Broadcast to every connected client. Anything fired *inside* an eval routes through `repl.output` instead.

```json
{"jsonrpc":"2.0","method":"repl.log","params":{"line":"<engine error text>","stream":"stderr"}}
```

### repl.reload

Fires when the project's filesystem changes (script saved, resource reimported, autoload added) or when the runtime endpoint goes away while the editor stays up. Clients that cache session-state references should treat this as a hint to re-resolve.

```json
{"jsonrpc":"2.0","method":"repl.reload","params":{"reason":"sources_changed"|"runtime_endpoint_gone"}}
```

### repl.shutdown

Sent right before the server stops accepting connections (editor closing, addon disabled). The server flushes synchronously, then closes the socket.

```json
{"jsonrpc":"2.0","method":"repl.shutdown","params":{"reason":"server stop"}}
```

---

## RPC-layer error codes

These appear in `error.code`, not `result.kind`. They indicate protocol-level failures.

| Code | Constant | Meaning |
|---|---|---|
| -32700 | `PARSE_ERROR` | Request line wasn't valid JSON |
| -32600 | `INVALID_REQUEST` | Empty batch, or batch item that isn't an object |
| -32601 | `METHOD_NOT_FOUND` | `method` doesn't name a registered method |

The `INVALID_PARAMS` (-32602) and `INTERNAL_ERROR` (-32603) codes are defined by JSON-RPC 2.0 but this server does not emit them — non-object `params` is silently coerced to `{}`, and uncaught exceptions in dispatched methods are not currently wrapped.

---

## Connection limits

- Maximum simultaneous TCP connections: **8** (configurable in `jsonrpc_server.gd`)
- Concurrent `repl.eval` on the same session are serialized
- Different sessions can run in parallel
- The worker thread polls for new data every 50 ms
