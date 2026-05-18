# godot-repl

> Token is language. Language is evaluation. Evaluation is the universal tool.

A Godot 4.x addon that lets AI agents evaluate raw GDScript inside the running editor (or its runtime child process) over local JSONRPC TCP. No predefined tools, no MCP wrappers — the engine's native scripting language *is* the interface.

This repo ships two artifacts:

- **Godot addon** at `addons/godot-repl/` — copy into any Godot 4.x project to expose the JSONRPC server.
- **Claude Code / Codex plugin** at `plugins/godot-repl/` — installable via marketplace; bundles two skills (`godot-bootstrap`, `godot-repl`) that teach an agent how to set up and use the addon.

## Why

The future of AI agent infrastructure is not predefined tools / RPC schemas / CLI wrappers. godot-repl proves it for Godot/GDScript — and uses Godot's own infrastructure (`JSONRPC`, `TCPServer`, GDScript hot-reload) rather than reimplementing parallel scaffolding.

## Architecture

The addon spawns a TCP JSONRPC server on `127.0.0.1:6010` from an `EditorPlugin`. Agents send `{"method":"repl.eval","params":{"code":"..."}}`; the server evaluates the GDScript on the engine's main thread using `set_source_code()` + `reload(true)`, then calls a generated `_eval_N()` method on a persistent instance. Member variables persist across calls via Godot's hot-reload state preservation. A parallel server runs in the runtime process at port 6011, letting agents introspect a running game.

## Requirements

- **Godot 4.x** (developed against 4.6 beta; expected to work on 4.2+)
- An AI agent runtime that can speak JSONRPC over TCP — Claude Code, Codex CLI, Cursor, or anything that can open a TCP socket and write NDJSON.

## Install

### As a Claude Code plugin

Install directly from the public GitHub repository:

```
/plugin marketplace add FrostyLeaves/godot-repl
/plugin install godot-repl@godot-repl
```

Two skills become available — ask Claude to "set up godot-repl on this project" and it will follow the `godot-bootstrap` skill.

### As a Codex plugin

Clone the published repository, then point Codex at its marketplace manifest:

```bash
git clone https://github.com/FrostyLeaves/godot-repl.git
cd godot-repl
```

Codex picks up the marketplace manifest at `.agents/plugins/marketplace.json` from this checkout. See your Codex CLI docs for the exact `plugin add` invocation.

### Manual addon install

```bash
git clone --depth 1 https://github.com/FrostyLeaves/godot-repl.git /tmp/godot-repl-src
mkdir -p <your-project>/addons
cp -r /tmp/godot-repl-src/addons/godot-repl <your-project>/addons/
```

Then in the Godot editor: **Project → Project Settings → Plugins → godot-repl → Enable**. Verify `<your-project>/.godot/repl_endpoint.json` exists.

## Quick test

With the plugin enabled and the editor open:

```bash
./addons/godot-repl/repl.sh -e 'Engine.get_version_info().string'
# → 4.6.stable
```

Windows: `addons\godot-repl\repl.bat -e "Engine.get_version_info().string"`

## Project layout

```
godot-repl/
├── README.md
├── LICENSE                          # MIT
├── CHANGELOG.md
├── .claude-plugin/marketplace.json  # Claude Code marketplace manifest
├── .agents/plugins/marketplace.json # Codex marketplace manifest
├── plugins/godot-repl/              # Claude / Codex plugin source
│   └── skills/
│       ├── godot-bootstrap/         # bootstrap skill
│       └── godot-repl/              # main REPL skill
├── addons/godot-repl/               # Godot addon (copy into target project)
│   ├── plugin.cfg
│   ├── plugin.gd                    # EditorPlugin entry
│   ├── server/                      # TCP + JSONRPC dispatch
│   ├── evaluator/                   # hot-reload-based eval
│   ├── runtime/                     # autoload for runtime endpoint
│   ├── ability_registry.gd          # godot-agent-* extension hub
│   ├── endpoint_writer.gd
│   └── repl.sh / repl.bat           # wrapper CLIs
└── tests/                           # 21 headless GDScript test files
```

## License

[MIT](LICENSE).
