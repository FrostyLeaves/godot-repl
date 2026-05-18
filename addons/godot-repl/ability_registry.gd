# Registry for `godot-agent-*` extension packages.
#
# An ability is a unit of functionality bundled into its own addon (e.g.
# `godot-agent-vision` providing OCR / scene rendering, `godot-agent-input`
# providing synthetic input). Each ability registers itself with godot-repl
# at plugin-load time; agents then discover the installed abilities in two
# tiers:
#   Tier 1 (`repl.abilities`)     — short {name, description, version} list
#   Tier 2 (`repl.get_ability`)   — full manifest including the markdown doc
#
# The registry also mirrors its state to `<proj>/.godot/repl_abilities/`
# (index.json + one `<name>.md` per ability) so external tools that don't
# speak JSONRPC can still see what's installed.
#
# Lifecycle:
#   - Extension plugins call `register(manifest)` in their `_enter_tree`.
#   - They MUST call `unregister(name)` in their `_exit_tree` so disabling
#     the addon also drops it from the registry.
#   - The static dict persists across godot-repl plugin reloads within the
#     same editor session; it's wiped only when the editor process exits.
#
# Manifest shape (Dictionary):
#   {
#     "name":        "godot-agent-vision",     # unique id, required
#     "description": "screen capture, OCR ...", # 1-line summary, required
#     "version":     "1.0",                     # optional
#     "doc":         "<markdown body>",         # full doc, optional
#   }
extends RefCounted
class_name GodotReplAbilityRegistry

const _MIRROR_SUBDIR := ".godot/repl_abilities"
const _INDEX_FILE := "index.json"

static var _entries: Array[Dictionary] = []

# ---- Mutators (called by extension plugins) ----

static func register(manifest: Dictionary) -> void:
	var name = manifest.get("name", "")
	if name == "":
		push_warning("[godot-repl] ability without 'name' ignored")
		return
	# Replace by name; otherwise append.
	for i in _entries.size():
		if _entries[i].get("name") == name:
			_entries[i] = manifest.duplicate(true)
			_flush_disk()
			return
	_entries.append(manifest.duplicate(true))
	_flush_disk()

static func unregister(name: String) -> void:
	var i := 0
	while i < _entries.size():
		if _entries[i].get("name") == name:
			_entries.remove_at(i)
		else:
			i += 1
	_flush_disk()

static func clear_all() -> void:
	_entries.clear()
	_flush_disk()

# ---- Queries (called by MethodRegistry / external tools) ----

static func list() -> Array:
	# Tier 1 — short list without the full doc payload.
	var out: Array = []
	for e in _entries:
		out.append({
			"name": e.get("name", ""),
			"description": e.get("description", ""),
			"version": e.get("version", ""),
		})
	return out

static func get_ability(name: String) -> Variant:
	for e in _entries:
		if e.get("name") == name:
			return e.duplicate(true)
	return null

# ---- Disk mirror ----

static func _flush_disk() -> void:
	var dir := ProjectSettings.globalize_path("res://") + _MIRROR_SUBDIR
	var err := DirAccess.make_dir_recursive_absolute(dir)
	if err != OK and err != ERR_ALREADY_EXISTS:
		push_warning("[godot-repl] could not create abilities mirror dir: err=%d" % err)
		return
	# Stale per-ability .md files from removed entries — purge before write.
	_purge_stale_files(dir)
	var index: Array = []
	for e in _entries:
		var name: String = e.get("name", "")
		if name == "":
			continue
		index.append({
			"name": name,
			"description": e.get("description", ""),
			"version": e.get("version", ""),
		})
		var doc_path := dir + "/" + name + ".md"
		var f := FileAccess.open(doc_path, FileAccess.WRITE)
		if f != null:
			f.store_string(e.get("doc", ""))
			f.close()
	var idx_path := dir + "/" + _INDEX_FILE
	var idx_f := FileAccess.open(idx_path, FileAccess.WRITE)
	if idx_f != null:
		idx_f.store_string(JSON.stringify(index, "  "))
		idx_f.close()

static func _purge_stale_files(dir: String) -> void:
	var live_names := {}
	for e in _entries:
		var n: String = e.get("name", "")
		if n != "":
			live_names[n + ".md"] = true
	var d := DirAccess.open(dir)
	if d == null:
		return
	for fname in d.get_files():
		if fname == _INDEX_FILE:
			continue
		if not fname.ends_with(".md"):
			continue
		if not live_names.has(fname):
			d.remove(fname)
