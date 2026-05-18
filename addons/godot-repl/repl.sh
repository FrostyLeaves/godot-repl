#!/usr/bin/env bash
# Wrapper CLI for godot-repl. Reads .godot/repl_endpoint.json, opens one TCP
# connection, sends one JSONRPC request, streams notifications, reads the
# final response by id, prints the result.
#
# Recommended path for agents in single-call scenarios - fewer tokens and
# fewer quote-escape mistakes than constructing JSONRPC envelopes by hand.
#
# Use raw JSONRPC over TCP (see SKILL.md "Advanced") when you need:
#   - mid-flight `repl.cancel` (requires a separate concurrent connection)
#   - JSONRPC 2.0 batch requests
#   - multi-method persistent sessions
set -euo pipefail

PROJECT="${GODOT_PROJECT:-$(pwd)}"
TARGET="${REPL_TARGET:-editor}"
ENDPOINT="$PROJECT/.godot/repl_endpoint.json"
METHOD="repl.eval"
CODE=""
SESSION=""
TIMEOUT_MS=""
SERIALIZE=""
JSON_OUT=0

usage() {
  cat <<'EOF'
Usage: repl.sh [options] [code]
  -e, --eval CODE         Evaluate CODE
  -f, --file PATH         Evaluate file contents (preserves newlines)
  -V, --validate          Use repl.validate instead of repl.eval
  --target NAME           editor | runtime (default: editor)
  --project PATH          Path to the Godot project (default: pwd)
  --session NAME          Session id (default: server's "default")
  --timeout-ms N          Per-call timeout in ms (default: 60000)
  --serialize JSON        Serialize opts, e.g. '{"depth":5,"max_items":500}'
  --json                  Output the full JSON response, not just value_repr.
                          Notifications received during the call are also
                          relayed on stdout in this mode (one JSON per line).
  -                       Read code from stdin (best for multi-line GDScript)
  -h, --help              Show help

During an eval, the server pushes JSONRPC notifications (`repl.output`,
`repl.log`) on the same connection BEFORE the final response. The wrapper:
  - streams notification payloads to stderr (you see prints / warnings live)
  - waits for the response line matching the request id
  - returns the response in either pretty or --json form

Exit codes:
  0 success | 1 runtime_error | 2 compile_error | 3 endpoint not found | 4 timeout / no response
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -e|--eval) CODE="$2"; shift 2 ;;
    -f|--file)
      if [ ! -f "$2" ]; then
        echo "ERROR: -f file not found: $2" >&2
        echo "  (path is resolved relative to: $(pwd))" >&2
        exit 3
      fi
      CODE=$(cat "$2")
      shift 2
      ;;
    -V|--validate) METHOD="repl.validate"; shift ;;
    --target) TARGET="$2"; shift 2 ;;
    --project) PROJECT="$2"; ENDPOINT="$PROJECT/.godot/repl_endpoint.json"; shift 2 ;;
    --session) SESSION="$2"; shift 2 ;;
    --timeout-ms) TIMEOUT_MS="$2"; shift 2 ;;
    --serialize) SERIALIZE="$2"; shift 2 ;;
    --json) JSON_OUT=1; shift ;;
    -) CODE=$(cat); shift ;;
    -h|--help) usage; exit 0 ;;
    *) if [ -z "$CODE" ]; then CODE="$1"; shift; else echo "unknown arg: $1" >&2; exit 3; fi ;;
  esac
done

if [ ! -f "$ENDPOINT" ]; then
  echo "ERROR: endpoint file not found: $ENDPOINT" >&2
  echo "  Is the godot-repl plugin enabled in the editor?" >&2
  exit 3
fi

if command -v jq >/dev/null 2>&1; then
  PORT=$(jq -r ".$TARGET.port // empty | if type == \"number\" then (if floor == . then (floor | tostring) else tostring end) elif type == \"string\" then . else empty end" "$ENDPOINT")
  HOST=$(jq -r ".$TARGET.host // \"127.0.0.1\"" "$ENDPOINT")
else
  PORT=$(python3 -c "import json,sys; d=json.load(open('$ENDPOINT')); p=d.get('$TARGET',{}).get('port',''); print(int(p) if isinstance(p, float) and p.is_integer() else p)")
  HOST=$(python3 -c "import json,sys; d=json.load(open('$ENDPOINT')); print(d.get('$TARGET',{}).get('host','127.0.0.1'))")
fi

if [ -z "$PORT" ]; then
  echo "ERROR: no $TARGET endpoint in $ENDPOINT" >&2
  exit 3
fi
if ! [[ "$PORT" =~ ^[0-9]+$ ]]; then
  echo "ERROR: invalid $TARGET port in $ENDPOINT: $PORT" >&2
  exit 3
fi

# We use a fixed JSON-RPC request id so we can distinguish the response
# from intercalated notifications (`repl.output`, `repl.log` etc.) which
# have no `id` field.
EXPECTED_ID="godot-repl-cli-1"

# Build JSONRPC request. Pass CODE via env / --arg so arbitrary content -
# including triple quotes and embedded JSON - round-trips safely. Optional
# params are added conditionally.
if command -v jq >/dev/null 2>&1; then
  REQ=$(jq -nc \
    --arg c "$CODE" \
    --arg m "$METHOD" \
    --arg s "$SESSION" \
    --arg t "$TIMEOUT_MS" \
    --arg z "$SERIALIZE" \
    --arg i "$EXPECTED_ID" \
    '
      {jsonrpc:"2.0", method:$m, params:{code:$c}, id:$i}
      | if $s != "" then .params.session = $s else . end
      | if $t != "" then .params.timeout_ms = ($t | tonumber) else . end
      | if $z != "" then .params.serialize = ($z | fromjson) else . end
    ')
else
  REQ=$(CODE_ENV="$CODE" METHOD_ENV="$METHOD" SESSION_ENV="$SESSION" \
        TIMEOUT_ENV="$TIMEOUT_MS" SERIALIZE_ENV="$SERIALIZE" \
        ID_ENV="$EXPECTED_ID" python3 -c '
import json, os
code = os.environ["CODE_ENV"]
method = os.environ["METHOD_ENV"]
session = os.environ.get("SESSION_ENV", "")
timeout_ms = os.environ.get("TIMEOUT_ENV", "")
serialize = os.environ.get("SERIALIZE_ENV", "")
expected_id = os.environ["ID_ENV"]
params = {"code": code}
if session:
    params["session"] = session
if timeout_ms:
    params["timeout_ms"] = int(timeout_ms)
if serialize:
    params["serialize"] = json.loads(serialize)
print(json.dumps({"jsonrpc":"2.0", "method": method, "params": params, "id": expected_id}))
')
fi

# ----- Stream-aware NDJSON read loop --------------------------------------
#
# Open one duplex TCP connection via bash's /dev/tcp built-in. Send the
# request, then read lines until we get one whose `id` matches our request.
# Lines without `id` (notifications) are routed to stderr so the agent can
# see prints/warnings as they happen but stdout stays clean for the final
# response.
#
# /dev/tcp is bash-only (not POSIX) but available on bash with default
# compile flags on Linux, macOS, WSL, Git Bash. We chose it over `nc`
# because `nc`'s `head -1` pattern from the previous wrapper truncated
# the stream after the FIRST line, which broke the moment any notification
# arrived before the response.

# Determine timeout for read (in seconds). Default 65s (server default
# 60s + slack). With --timeout-ms, give 5s extra slack.
if [ -n "$TIMEOUT_MS" ]; then
  READ_TIMEOUT=$(( (TIMEOUT_MS / 1000) + 5 ))
  [ "$READ_TIMEOUT" -lt 5 ] && READ_TIMEOUT=5
else
  READ_TIMEOUT=65
fi

if ! exec 3<>/dev/tcp/$HOST/$PORT; then
  echo "ERROR: cannot connect to $HOST:$PORT" >&2
  exit 4
fi

# Send request, then read until matching id.
printf '%s\n' "$REQ" >&3

RESP=""
while IFS= read -r -t "$READ_TIMEOUT" -u 3 line; do
  [ -z "$line" ] && continue

  if command -v jq >/dev/null 2>&1; then
    ID_VAL=$(echo "$line" | jq -r '.id // empty' 2>/dev/null || echo "")
    MSG_METHOD=$(echo "$line" | jq -r '.method // empty' 2>/dev/null || echo "")
  else
    ID_VAL=$(echo "$line" | python3 -c "
import json, sys
try:
    d = json.loads(sys.stdin.read())
    v = d.get('id', '')
    print('' if v is None else v)
except Exception:
    print('')
" 2>/dev/null || echo "")
    MSG_METHOD=$(echo "$line" | python3 -c "
import json, sys
try:
    d = json.loads(sys.stdin.read())
    print(d.get('method', ''))
except Exception:
    print('')
" 2>/dev/null || echo "")
  fi

  if [ "$ID_VAL" = "$EXPECTED_ID" ]; then
    RESP="$line"
    break
  fi

  # Notification path: stream content to stderr (visible without polluting
  # stdout structured output). In --json mode, also relay the full line to
  # stdout so programmatic parsers can see notifications too.
  case "$MSG_METHOD" in
    repl.output|repl.log)
      if command -v jq >/dev/null 2>&1; then
        NOTE_LINE=$(echo "$line" | jq -r '.params.line // ""' 2>/dev/null || echo "")
      else
        NOTE_LINE=$(echo "$line" | python3 -c "
import json, sys
try:
    print(json.loads(sys.stdin.read()).get('params', {}).get('line', ''), end='')
except Exception:
    pass
" 2>/dev/null || echo "")
      fi
      [ -n "$NOTE_LINE" ] && printf '%s' "$NOTE_LINE" >&2
      ;;
    *)
      # Other notifications (repl.reload, repl.shutdown) - ignore silently.
      ;;
  esac

  if [ "$JSON_OUT" = "1" ]; then
    echo "$line"
  fi
done

exec 3<&-
exec 3>&-

if [ -z "$RESP" ]; then
  echo "ERROR: no response (server down or read timed out after ${READ_TIMEOUT}s)" >&2
  exit 4
fi

# ----- Final response handling --------------------------------------------

# Pick kind once for both --json and pretty paths.
if command -v jq >/dev/null 2>&1; then
  KIND=$(echo "$RESP" | jq -r '.result.kind // empty')
else
  KIND=$(echo "$RESP" | python3 -c "import json,sys; print(json.load(sys.stdin).get('result',{}).get('kind',''))")
fi

# --json mode: emit the full response, set exit code by kind.
if [ "$JSON_OUT" = "1" ]; then
  echo "$RESP"
  case "$KIND" in
    runtime_error) exit 1 ;;
    compile_error) exit 2 ;;
    timeout) exit 4 ;;
    cancelled) exit 1 ;;
    *) exit 0 ;;
  esac
fi

# Pretty-print mode (default).
if command -v jq >/dev/null 2>&1; then
  case "$KIND" in
    value) echo "$RESP" | jq -r '.result.value_repr // (.result.value | tostring)' ;;
    compile_ok) echo "COMPILE OK" ;;
    compile_error) echo "$RESP" | jq -r '.result.message' >&2; exit 2 ;;
    runtime_error) echo "$RESP" | jq -r '.result.message' >&2; exit 1 ;;
    timeout) echo "TIMEOUT" >&2; exit 4 ;;
    cancelled) echo "CANCELLED" >&2; exit 1 ;;
    *) echo "$RESP" ;;
  esac
else
  echo "$RESP"
fi
