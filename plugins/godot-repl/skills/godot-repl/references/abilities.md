# Authoring a `godot-agent-*` Ability Package

An *ability* is a `godot-agent-*` addon that extends godot-repl with a focused capability — `godot-agent-vision` for screen capture / OCR, `godot-agent-input` for synthetic input replay, `godot-agent-physics` for physics introspection, etc. Abilities register themselves with godot-repl at plugin-load time so agents discover them via `repl.abilities` and read their documentation via `repl.get_ability`.

This is the "no new methods" rule: instead of adding `repl.do_X`, ship `godot-agent-X`. The core REPL exposes only `repl.eval` and friends; everything else is an ability written in plain GDScript, registered in two lines, discoverable at runtime.

## Two-tier discovery

```
agent              godot-repl                  ability addon
  │ repl.abilities    │                              │
  ├──────────────────►│                              │
  │ ←── [{name, description, version}, ...]          │
  │                                                  │
  │ repl.get_ability  │                              │
  ├──────────────────►│                              │
  │ ←── {name, description, version, doc}            │
```

- **Tier 1 (`repl.abilities`)** — short list. Cheap. Agents call once at session start.
- **Tier 2 (`repl.get_ability`)** — full manifest including a markdown `doc`. Called when the agent decides the ability is relevant.

The agent reads Tier 1 → matches your `description` against the current task → fetches Tier 2 to learn your API → calls your ability's GDScript directly via `repl.eval`. No new JSONRPC methods. No wrappers.

## Manifest shape

```gdscript
{
    "name":        "godot-agent-vision",           # required; unique id
    "description": "screen capture, OCR, scene render",  # required; 1-line summary
    "version":     "1.0",                           # optional
    "doc":         "<full markdown>"                # optional but recommended
}
```

The markdown `doc` is the agent's contract with your ability. Cover:

- What this ability does in one paragraph
- The GDScript surface you expose (classes, autoload names, functions, signatures)
- Examples of REPL calls that exercise it
- Caveats (cost, side effects, platform constraints)

## Minimal ability

`addons/godot-agent-example/plugin.cfg`:

```ini
[plugin]
name="godot-agent-example"
description="A minimal godot-repl ability"
author="me"
version="0.1.0"
script="plugin.gd"
```

`addons/godot-agent-example/plugin.gd`:

```gdscript
@tool
extends EditorPlugin

const AbilityRegistry = preload("res://addons/godot-repl/ability_registry.gd")
const Example = preload("example.gd")

const MANIFEST = {
    "name": "godot-agent-example",
    "description": "Adds Example.hello() — proves the registry works",
    "version": "0.1.0",
    "doc": """
# godot-agent-example

A minimal ability. Provides one global function.

## API

`Example.hello(who: String) -> String` — returns `"hello, <who>"`.

## REPL example

```gdscript
return Example.hello("agent")
# → "hello, agent"
```
"""
}

func _enter_tree() -> void:
    AbilityRegistry.register(MANIFEST)
    add_autoload_singleton("Example", "res://addons/godot-agent-example/example.gd")

func _exit_tree() -> void:
    remove_autoload_singleton("Example")
    AbilityRegistry.unregister(MANIFEST["name"])
```

`addons/godot-agent-example/example.gd`:

```gdscript
extends Node

static func hello(who: String) -> String:
    return "hello, %s" % who
```

That's it. Two `_enter_tree` lines wire the ability into godot-repl's registry; agents now see it via `repl.abilities`.

## Disk mirror

The registry mirrors state to `<project>/.godot/repl_abilities/`:

- `index.json` — the same `abilities` list as `repl.abilities` returns
- `<name>.md` — the `doc` field for each ability

Non-JSONRPC consumers (humans browsing the project, build scripts, IDE extensions) can read these files directly. Stale `.md` files are pruned on each registry flush.

## When to write an ability vs just use `repl.eval`

Write an ability when:
- The functionality requires native code, a GDExtension, or external library calls — wrapping it as a regular `Resource` or autoload keeps the surface clean.
- Multiple REPL workflows benefit from the same helper — ability is a natural place for shared code.
- You want it discoverable — the ability registry is precisely how agents find it without you teaching them.

Just use `repl.eval` when:
- It's a one-off query or mutation
- The code is short and project-specific
- You're still exploring (crystallize to an ability once the API stabilizes)
