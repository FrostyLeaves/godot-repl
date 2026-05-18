# Wrapper Reference — `repl.sh` / `repl.bat`

The bundled wrappers handle endpoint discovery, JSONRPC envelope construction, NDJSON stream reading, and result parsing. Pass GDScript, get the result back. Fewer tokens and no quote-escaping mistakes vs constructing JSON-RPC envelopes by hand.

**Platform mapping:**
- **Windows (cmd / PowerShell / Git-Bash)** → always `repl.bat`
- **Linux / macOS** → `repl.sh`

`repl.sh` does NOT work under Git-Bash on Windows — it shells out to Python with MSYS-style paths Windows Python rejects. On any Windows shell, call `repl.bat` directly.

## Flags

| Flag | Purpose |
|---|---|
| `-e CODE` | Inline GDScript |
| `-f PATH` | GDScript from a file (preserves newlines). Fails fast with exit 3 if the path doesn't resolve. **PATH is relative to the current shell working directory, not the project root** — be explicit with `cd <project>` first, or pass an absolute path. **Keep `-f` scripts OUTSIDE the Godot project tree** (e.g. `/tmp/foo.gd`, or your shell's working dir if outside `res://`) — files inside `res://` get parsed by Godot's filesystem scanner as standalone scripts, and `-f` input often contains REPL-only constructs (top-level `return`, auto-return expressions) that would fail standalone compilation and clutter the editor's error list. |
| `-` | Read GDScript from stdin. Best for multi-line — no quote-escaping. |
| `-V`, `--validate` | Use `repl.validate` instead of `repl.eval` |
| `--target editor\|runtime` | Pick endpoint (default `editor`) |
| `--project PATH` | Project root (default: current directory) |
| `--session NAME` | Session id (default: server's `"default"`) |
| `--timeout-ms N` | Per-call timeout in ms (default 60000) |
| `--serialize JSON` | E.g. `'{"depth":5,"max_items":500}'` for deep SceneTree dumps |
| `--json` | Output the full JSON response object instead of just `value_repr` |
| `-h`, `--help` | Show help |

## Output modes

**Default** prints `value_repr` (short human-readable form):

```bash
$ ./repl.sh -e 'Engine.get_version_info().string'
4.6.stable

$ ./repl.sh -e 'Vector2(100, 200)'
(100, 200)
```

`--json` prints the full response on stdout (one JSON per line, including any notification lines received during the call):

```bash
$ ./repl.sh --json -e '1 + 2'
{"jsonrpc":"2.0","id":1,"result":{"kind":"value","value":3,"value_type":"int","value_repr":"3","took_ms":1,"call_id":42,"output":[]}}
```

Use `--json` whenever you need to branch on `kind` programmatically, read `output[]`, or capture `call_id`.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success (`kind: value` or `compile_ok`) |
| 1 | `runtime_error` or `cancelled` |
| 2 | `compile_error` |
| 3 | Setup error (endpoint file missing, `-f` path missing, bad args) |
| 4 | Timeout or no response |

Branch on exit code first; parse stdout second.

## Notifications stream to stderr

During an eval, the server pushes `repl.output` and `repl.log` notifications on the same connection. The wrapper relays them to **stderr** as they arrive, then waits for the response line matching the request id. So:

```bash
$ ./repl.sh - <<'EOF' 2>captured_prints.log
print("hello")
print("world")
return 42
EOF
42

$ cat captured_prints.log
hello
world
```

Stdout = final value. Stderr = print() / push_error() / push_warning() output. Clean separation.

## Multi-line GDScript

GDScript doesn't support `;` as a statement separator. Multi-line is mandatory beyond one expression. Three ways:

```bash
# stdin (best)
./repl.sh - <<'EOF'
var n = get_node_count()
return n * 2
EOF

# file
./repl.sh -f my_script.gd

# inline (works but quote-escaping is fiddly)
./repl.sh -e 'var n = get_node_count()
return n * 2'
```

Stdin avoids all quote-escaping. Prefer it for anything non-trivial.

### Windows-specific: prefer `-f` over `-e` for anything with quotes

On Windows shells (cmd, PowerShell, Git-Bash invoking `.bat`), `repl.bat -e "<code>"` is a quote-escape minefield. Inner `"` characters in dict/string literals get stripped by the shell before they reach the wrapper, producing confusing `Parse Error: Expected new line` or `Expected expression as dictionary key` failures that look like server bugs.

Rule: on Windows, **use `-f file.gd` for any GDScript that contains string or dict literals**. `-e` is fine for bareword expressions (`Engine.get_version_info().string`, `2 + 2`, `Vector2(1,2)`) but not for `'return {"a": 1}'`.

## Environment variables

| Variable | Effect |
|---|---|
| `GODOT_PROJECT` | Project root (same as `--project`) |
| `REPL_TARGET` | `editor` or `runtime` (same as `--target`) |

## When the wrapper isn't suitable

The wrapper is single-threaded and one-shot. Reach for raw JSONRPC over TCP (`references/raw-client.md`) when you need:

- **Mid-flight `repl.cancel`** — requires a *separate concurrent* connection while the eval is still running
- **JSONRPC 2.0 batch requests** — wrapper sends one request per invocation
- **Multiple methods over one persistent connection** — wrapper closes the socket after each call
