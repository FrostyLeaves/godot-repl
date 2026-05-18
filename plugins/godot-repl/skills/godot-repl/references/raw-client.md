# Raw JSONRPC Client

When the wrapper isn't enough — mid-flight cancel, batch requests, persistent multi-call connections, or simply working around a wrapper edge case — raw NDJSON over TCP is straightforward.

## Three rules

1. **Loop-read NDJSON, filter by `id`.** The server may push notifications (`repl.output`, `repl.log`) BEFORE the final response. Single-`readline` patterns are wrong.
2. **Bind `id` to a known value** and match exactly.
3. **Close the socket when done.** Server caps at 8 concurrent connections.

## PowerShell

Here-strings (`@'...'@`) avoid all quote-escaping for multi-line GDScript:

```powershell
$project = "C:\path\to\project"
$ep = Get-Content "$project\.godot\repl_endpoint.json" -Raw | ConvertFrom-Json
$host_ = $ep.editor.host
$port = $ep.editor.port

$code = @'
var root = EditorInterface.get_edited_scene_root()
var info = []
for c in root.get_children():
    info.append({"name": c.name, "type": c.get_class()})
return info
'@

$req = @{
    jsonrpc = "2.0"
    method = "repl.eval"
    params = @{ code = $code }
    id = 1
} | ConvertTo-Json -Compress -Depth 10

$client = New-Object System.Net.Sockets.TcpClient($host_, [int]$port)
$stream = $client.GetStream()
$writer = New-Object System.IO.StreamWriter($stream)
$reader = New-Object System.IO.StreamReader($stream)
$writer.WriteLine($req); $writer.Flush()

while ($true) {
    $line = $reader.ReadLine()
    if ($null -eq $line) { break }
    $msg = $line | ConvertFrom-Json
    if ($msg.id -eq 1) { $response = $msg; break }
    if ($msg.method -in @('repl.output','repl.log')) {
        [Console]::Error.Write($msg.params.line)
    }
}
$client.Close()

$response.result | ConvertTo-Json -Depth 10
```

## Bash (POSIX)

Uses bash's built-in `/dev/tcp` (no `nc` needed):

```bash
PROJECT=/path/to/project
HOST=$(jq -r '.editor.host' "$PROJECT/.godot/repl_endpoint.json")
PORT=$(jq -r '.editor.port' "$PROJECT/.godot/repl_endpoint.json")

CODE='var root = EditorInterface.get_edited_scene_root()
return root.get_child_count()'

REQ=$(jq -nc --arg c "$CODE" '{jsonrpc:"2.0",method:"repl.eval",params:{code:$c},id:1}')

exec 3<>/dev/tcp/$HOST/$PORT
echo "$REQ" >&3

while IFS= read -r -t 65 -u 3 line; do
    id=$(echo "$line" | jq -r '.id // empty')
    if [ "$id" = "1" ]; then
        echo "$line" | jq '.result'
        break
    fi
done
exec 3<&-
```

## Python

Often the lightest dependency footprint:

```python
import json, socket

with open("/path/to/project/.godot/repl_endpoint.json") as f:
    ep = json.load(f)["editor"]

code = '''
var root = EditorInterface.get_edited_scene_root()
return root.get_child_count()
'''

req = {"jsonrpc": "2.0", "method": "repl.eval", "params": {"code": code}, "id": 1}

with socket.create_connection((ep["host"], ep["port"])) as s:
    s.sendall((json.dumps(req) + "\n").encode())
    buf = b""
    while True:
        chunk = s.recv(65536)
        if not chunk:
            break
        buf += chunk
        while b"\n" in buf:
            line, buf = buf.split(b"\n", 1)
            msg = json.loads(line)
            if msg.get("id") == 1:
                print(json.dumps(msg["result"], indent=2))
                exit(0)
            # notifications: msg["method"] in ("repl.output", "repl.log", ...)
```

## Mid-flight cancel

Cancel is the one case where you genuinely need two concurrent connections — the wrapper can't do this in a single invocation because its TCP socket is blocked waiting for the eval response.

```
agent → conn A: repl.eval (id=1)             # blocks A reading until done
agent reads A's first response chunk → learns call_id (e.g. 42)
agent → conn B: repl.cancel (id=2, params.id=42)
conn B returns: {kind: ok, was_running: true}
conn A returns: {kind: cancelled, call_id: 42}
```

**Caveat:** cancel only stops the server from waiting. The user GDScript coroutine on the engine main thread continues running. Side effects can still happen.

## Batch

JSON-RPC 2.0 batch: send a JSON array of requests on one line, receive an array of responses (notifications still arrive interleaved on the stream). Order is not guaranteed — match by `id`.

```json
[
  {"jsonrpc":"2.0","method":"repl.info","params":{},"id":10},
  {"jsonrpc":"2.0","method":"repl.eval","params":{"code":"1+2"},"id":11},
  {"jsonrpc":"2.0","method":"repl.eval","params":{"code":"3+4"},"id":12}
]
```

Useful when several quick calls would otherwise pay TCP-roundtrip cost each. For data-dependent calls use a `--session` and let server-side state carry forward instead.
