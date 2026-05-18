# Recipes

Ready-to-paste GDScript for common REPL operations. Each is one or two lines you can drop straight into `repl.sh -e '...'` (Linux/macOS) or `repl.bat -e "..."` (Windows) or stdin.

> ## ⚠ Indentation rule — read first
>
> GDScript rejects mixed tabs/spaces in one file. The REPL evaluator splices your code into a synthesized wrapper that uses **tabs**, so **every multi-line construct you send must also use tabs**, not 4 spaces. This includes:
>
> - `func` bodies, `if/else`, `for`, `while`, `match` blocks
> - **Continuation lines of multi-line `Dictionary` and `Array` literals** — including ones inside `func_call({...multi-line...})`
> - Block strings (`"""…"""`) span lines that look indented
>
> Mixing tabs and 4-space indentation produces a `compile_error` like `Parse Error: Expected expression as dictionary key` even though the dict syntax looks correct — what failed was the indentation, not the dict.
>
> Quick fixes when you hit this:
> 1. Replace all leading whitespace with `\t` in your input file
> 2. OR rewrite a multi-line dict literal as imperative statements: `var d := {}; d["key"] = value; ...; my_func(d)` — no continuation lines, no indentation issue
> 3. OR collapse the dict to one line if it fits

## Discovery & introspection

Before calling APIs you're not 100% sure about — check first. `ClassDB` is the source of truth, version-accurate, no docs lookup required.

### Quick checks

```gdscript
# Does a class exist?
ClassDB.class_exists("CharacterBody2D")            # → true

# Does a class have a method?
ClassDB.class_has_method("Node", "add_child")      # → true

# Find inheritance — is X a subclass of Y?
ClassDB.is_parent_class("Camera2D", "Node2D")      # → true

# What's the parent class?
ClassDB.get_parent_class("Camera2D")               # → "Node2D"

# All direct subclasses of a class (in this Godot build)
ClassDB.get_inheriters_from_class("Node3D")        # → ["Camera3D", "MeshInstance3D", ...]
```

### Find a method by name fragment

```gdscript
ClassDB.class_get_method_list("Node").filter(
    func(m): return "child" in m.name
).map(func(m): return m.name)
# → ["add_child", "remove_child", "move_child", "find_child", "get_child", ...]
```

### Get full method signature (return type, args)

```gdscript
ClassDB.class_get_method_list("PackedScene").filter(
    func(m): return m.name == "pack"
)[0]
# → {
#     "name": "pack", "return": {...type info...},
#     "args": [{"name": "path", "type": Node, ...}],
#     "flags": ..., "default_args": [...]
#   }
```

### Properties and signals

```gdscript
# All properties — name, type, default, hint
ClassDB.class_get_property_list("Sprite2D")

# Just property names
ClassDB.class_get_property_list("Sprite2D").map(func(p): return p.name)

# All signals
ClassDB.class_get_signal_list("Button")
# → [{"name": "pressed", "args": [], ...}, {"name": "toggled", "args": [...]}]
```

### Engine globals

```gdscript
# All singletons (autoloads + engine globals like Engine, OS, Input, ProjectSettings)
Engine.get_singleton_list()

# Godot version (for matching docs URL)
Engine.get_version_info().string          # → "4.6.stable"

# Render driver / platform info
OS.get_name()                             # → "Windows" | "Linux" | "macOS" | ...
RenderingServer.get_rendering_device()
```

### Project-loaded classes

```gdscript
# class_name globals defined in your project
ProjectSettings.get_global_class_list()
# → [{"class": "MyClass", "base": "Node", "path": "res://my_class.gd"}, ...]
```

When `ClassDB` doesn't help (conceptual lifecycle, idiom, "why does X behave this way") — Godot's official docs at `https://docs.godotengine.org/en/<version>/` are the next stop. Read `Engine.get_version_info().string` to pick the right URL prefix.

## SceneTree

```gdscript
# All nodes in the current edited scene
var root = EditorInterface.get_edited_scene_root()
var out = []
var stack = [root]
while not stack.is_empty():
    var n = stack.pop_back()
    out.append({"path": root.get_path_to(n), "type": n.get_class(), "name": n.name})
    for c in n.get_children():
        stack.push_back(c)
return out

# Find a node by name (BFS)
EditorInterface.get_edited_scene_root().find_child("Player", true, false)

# Get a Node3D's transform
var n = EditorInterface.get_edited_scene_root().get_node("Player")
return {"pos": n.position, "rot": n.rotation_degrees, "scale": n.scale}
```

## Mutate a scene

When the editor is open — which is the normal REPL setup — **prefer `EditorInterface` and the live edited scene tree**. It works through the editor's normal pipeline: signals fire, plugins react, undo history records, the editor UI updates immediately. `PackedScene.pack` is a fallback for offline / batch work, not the default.

### Live edit via EditorInterface (default for editor endpoint)

**`open_scene_from_path` is asynchronous.** It queues the open and returns immediately; `get_edited_scene_root()` will return `null` (or the previously-edited scene) for several frames after the call. You must `await` until the swap completes:

```gdscript
EditorInterface.open_scene_from_path("res://main.tscn")
# Poll until the edited scene is what we asked for. ~1-10 frames typical.
var ml := Engine.get_main_loop()
var root: Node = null
for _i in range(120):    # cap at 120 frames so we don't hang
    await ml.process_frame
    root = EditorInterface.get_edited_scene_root()
    if root != null and root.scene_file_path == "res://main.tscn":
        break
assert(root != null, "open_scene_from_path did not settle in 120 frames")

root.get_node("Player").position = Vector2(100, 200)
EditorInterface.save_scene()                  # commit through the editor pipeline
```

If you can guarantee the scene is already open (e.g. it's the current tab the user has focused), skip `open_scene_from_path` and read `get_edited_scene_root()` directly — no async wait needed.

```gdscript
# Add a node to the currently edited scene
var root = EditorInterface.get_edited_scene_root()

var sprite = Sprite2D.new()
sprite.name = "Logo"
sprite.texture = load("res://icon.svg")
root.add_child(sprite)
sprite.owner = root                           # required for it to persist in the .tscn

EditorInterface.save_scene()
# Or: EditorInterface.mark_scene_as_unsaved() if you want the user to review and Ctrl+S
```

### Pack-and-save (fallback for batch / programmatic / offline)

Only when the editor isn't open or you're processing many scenes in a loop. Two caveats:

1. **The editor's in-memory copy doesn't update.** If the scene you save is currently open in the editor, that tab still shows the pre-save version until you close and reopen.
2. **`PackedScene.pack` has subtle semantics** — top-level `var`s declared in REPL session scope can cause child nodes to be dropped silently. If your build is anything beyond a one-liner, wrap it in a local function.

```gdscript
func _build() -> int:
	var packed = load("res://main.tscn") as PackedScene
	var root = packed.instantiate()
	root.get_node("Player").position = Vector2(100, 200)
	var new_packed = PackedScene.new()
	new_packed.pack(root)
	ResourceSaver.save(new_packed, "res://main.tscn")
	root.queue_free()
	return new_packed.get_state().get_node_count()

return _build()
```

**Use a top-level `func`, not a lambda**: `var _build = func() -> Dictionary: ...` followed by multi-line body produces `Parse Error: Expected indented block after lambda declaration`. GDScript lambdas only accept a single-line body. For multi-statement helpers in REPL, always use named top-level `func`.

## ProjectSettings

```gdscript
# Read
ProjectSettings.get_setting("rendering/renderer/rendering_method")

# Write — set_initial_value is required for newly-created keys to actually
# persist to disk; without it, the engine treats current=default and skips writing
ProjectSettings.set_setting("application/run/main_scene", "res://main.tscn")
ProjectSettings.set_initial_value("application/run/main_scene", "")
ProjectSettings.save()
```

**Race-with-editor caveat:** `ProjectSettings.save()` can race with the editor's own write-back of `project.godot` (e.g. when a plugin's `_enter_tree` runs `add_autoload_singleton` shortly after, or when the editor flushes its in-memory project settings). Symptom: `save()` returns `OK`, in-memory value is correct, but `project.godot` on disk doesn't yet show the line. Two mitigations:

```gdscript
# Mitigation 1: verify-and-retry — read the disk file directly (NOT via res://,
# which caches) and re-save if the value isn't there yet.
ProjectSettings.set_setting("application/run/main_scene", "res://main.tscn")
ProjectSettings.set_initial_value("application/run/main_scene", "")
ProjectSettings.save()
var abs_path := ProjectSettings.globalize_path("res://project.godot")
var contents := FileAccess.get_file_as_string(abs_path)
if not contents.contains("run/main_scene"):
    ProjectSettings.save()    # second save settles after the editor's flush
```

```gdscript
# Mitigation 2: do the write in a fresh repl.eval call AFTER any plugin-enable
# step. The editor's own flushes happen during plugin load; a follow-up eval
# avoids the race entirely.
```

**Verify on disk via `FileAccess` + `globalize_path`, NOT via `ConfigFile.load("res://project.godot")`.** While the editor is running, the `res://` resource cache serves a pre-save snapshot of `project.godot` for ~1 frame after `save()`, so `ConfigFile.load(...).get_value(...)` can return the old value even though `grep` on the same file (via the OS) shows the new one. Use `FileAccess.open(ProjectSettings.globalize_path("res://project.godot"), FileAccess.READ)` or shell out for ground-truth checks.

## Resources

```gdscript
# Save an arbitrary resource
var mat = StandardMaterial3D.new()
mat.albedo_color = Color.RED
ResourceSaver.save(mat, "res://materials/red.tres")
```

```gdscript
# Force-reload (bypass ResourceLoader cache)
var fresh = ResourceLoader.load("res://my_script.gd", "", ResourceLoader.CACHE_MODE_REPLACE)
```

**Cache caveat after writing a `.tscn`:** If you wrote a scene file via `FileAccess` or `PackedScene.save` and want to immediately `load` and `instantiate` it, do so in a **fresh `repl.eval` call**. Within the same eval where you wrote the file, `ResourceLoader.load(...)` may still return a previously-cached `PackedScene`, and `CACHE_MODE_REPLACE` doesn't reliably evict it mid-eval. Splitting "write" and "load+verify" across two REPL calls gives the engine a chance to flush.

## EditorInterface

```gdscript
# Open a scene in the editor's main tab
EditorInterface.open_scene_from_path("res://main.tscn")

# Edit a script in the editor
EditorInterface.edit_script(load("res://player.gd"))

# Play / stop
EditorInterface.play_main_scene()
EditorInterface.stop_playing_scene()

# Force-rescan res:// (after writing files outside the editor)
EditorInterface.get_resource_filesystem().scan()
```

## Runtime endpoint (port 6011)

These work only when the project is running (Play button or `godot -d --path <proj>`):

```gdscript
# Currently running SceneTree
get_tree().get_root()

# All Camera3D nodes in the running game
var cams = []
var stack = [get_tree().get_root()]
while not stack.is_empty():
    var n = stack.pop_back()
    if n is Camera3D:
        cams.append({"path": str(n.get_path()), "pos": n.global_position})
    for c in n.get_children():
        stack.push_back(c)
return cams

# Set Node properties on the running game
get_tree().get_root().get_node("Main/Player").position = Vector2(0, 0)

# Pause / unpause
get_tree().paused = true
```

## File I/O

```gdscript
# Read text
FileAccess.get_file_as_string("res://config.json")

# Write text
var f = FileAccess.open("user://state.json", FileAccess.WRITE)
f.store_string(JSON.stringify({"score": 100}))
f.close()
```

## Promote to a helper file

When you've explored a pattern that's worth keeping, move it to `res://repl_helpers/your_helper.gd`:

```gdscript
# res://repl_helpers/scene_inspector.gd
extends RefCounted

static func dump(root: Node) -> Array:
    var out = []
    var stack = [root]
    while not stack.is_empty():
        var n = stack.pop_back()
        out.append({"path": root.get_path_to(n), "type": n.get_class()})
        for c in n.get_children():
            stack.push_back(c)
    return out
```

Then from REPL:

```bash
./repl.sh -e 'return load("res://repl_helpers/scene_inspector.gd").dump(EditorInterface.get_edited_scene_root())'
```

This pattern fits longer orchestration (build a scene, configure many settings, mass resource operations). Inline is fine for shorter work — pick what feels right.
