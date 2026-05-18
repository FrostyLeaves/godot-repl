# Variant → JSON-serializable Variant. Handles depth limits, max-items
# truncation, and special encodings for Object/Resource/built-in math types.
# Cycle safety comes from the depth limit, not from a separate seen-set.
extends RefCounted
class_name GodotReplResultSerializer

const _DEFAULT_DEPTH := 3
const _DEFAULT_MAX_ITEMS := 100
const _DEFAULT_MAX_STRING_LEN := 200

static func serialize(v: Variant, opts: Dictionary = {}) -> Variant:
	var depth: int = opts.get("depth", _DEFAULT_DEPTH)
	var max_items: int = opts.get("max_items", _DEFAULT_MAX_ITEMS)
	var max_string_len: int = opts.get("max_string_len", _DEFAULT_MAX_STRING_LEN)
	return _serialize_inner(v, depth, max_items, max_string_len)

static func _serialize_inner(v: Variant, depth_left: int, max_items: int, max_string_len: int) -> Variant:
	var t := typeof(v)
	match t:
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING, TYPE_STRING_NAME:
			return v
		TYPE_ARRAY:
			return _serialize_array(v, depth_left, max_items, max_string_len)
		TYPE_DICTIONARY:
			return _serialize_dict(v, depth_left, max_items, max_string_len)
		TYPE_VECTOR2:
			return {"_type": "Vector2", "x": v.x, "y": v.y}
		TYPE_VECTOR2I:
			return {"_type": "Vector2i", "x": v.x, "y": v.y}
		TYPE_VECTOR3:
			return {"_type": "Vector3", "x": v.x, "y": v.y, "z": v.z}
		TYPE_VECTOR3I:
			return {"_type": "Vector3i", "x": v.x, "y": v.y, "z": v.z}
		TYPE_COLOR:
			return {"_type": "Color", "r": v.r, "g": v.g, "b": v.b, "a": v.a}
		TYPE_OBJECT:
			return _serialize_object(v, max_string_len)
		_:
			return {"_repr": _truncate(var_to_str(v), max_string_len), "_type": _type_name(t)}

static func _serialize_array(arr: Array, depth_left: int, max_items: int, max_string_len: int) -> Variant:
	if depth_left <= 0:
		return {"_repr": "(truncated depth)"}
	var out := []
	var i := 0
	while i < arr.size():
		if i >= max_items:
			out.append("...(%d more)" % (arr.size() - max_items))
			break
		out.append(_serialize_inner(arr[i], depth_left - 1, max_items, max_string_len))
		i += 1
	return out

static func _serialize_dict(d: Dictionary, depth_left: int, max_items: int, max_string_len: int) -> Variant:
	if depth_left <= 0:
		return {"_repr": "(truncated depth)"}
	var out := {}
	var keys := d.keys()
	var i := 0
	for k in keys:
		if i >= max_items:
			out["_overflow"] = "...(%d more)" % (keys.size() - max_items)
			break
		var sk: String = k if (k is String) else str(k)
		out[sk] = _serialize_inner(d[k], depth_left - 1, max_items, max_string_len)
		i += 1
	return out

static func _serialize_object(obj: Object, max_string_len: int) -> Variant:
	var class_name_str := _object_class(obj)
	var id := obj.get_instance_id() if is_instance_valid(obj) else 0
	var repr_str := _truncate(var_to_str(obj), max_string_len)
	var out := {
		"_object": class_name_str,
		"_id": id,
		"_repr": repr_str,
	}
	if obj is Resource:
		out["resource_path"] = (obj as Resource).resource_path
	return out

static func _truncate(s: String, max_len: int) -> String:
	if max_len <= 0 or s.length() <= max_len:
		return s
	# Embed the limit value in the marker so agents reading truncated output
	# know exactly which knob to turn (`params.serialize.max_string_len`).
	return s.substr(0, max_len) + "…(truncated at %d chars; raise via params.serialize.max_string_len)" % max_len

static func _object_class(obj: Object) -> String:
	if obj == null or not is_instance_valid(obj):
		return "<freed>"
	var s := obj.get_class()
	var script: Script = obj.get_script()
	if script and script is GDScript and (script as GDScript).get_global_name() != "":
		return (script as GDScript).get_global_name()
	return s

# Kept for backwards compatibility (no callers remain in this file; _truncate
# is preferred). Drops at the spec default of 200 chars.
static func _safe_var_to_str(v: Variant) -> String:
	return _truncate(var_to_str(v), _DEFAULT_MAX_STRING_LEN)

static func _type_name(t: int) -> String:
	match t:
		TYPE_NIL: return "null"
		TYPE_BOOL: return "bool"
		TYPE_INT: return "int"
		TYPE_FLOAT: return "float"
		TYPE_STRING: return "String"
		TYPE_STRING_NAME: return "StringName"
		TYPE_ARRAY: return "Array"
		TYPE_DICTIONARY: return "Dictionary"
		TYPE_VECTOR2: return "Vector2"
		TYPE_VECTOR3: return "Vector3"
		TYPE_COLOR: return "Color"
		TYPE_OBJECT: return "Object"
		_: return "Variant(%d)" % t

static func value_type(v: Variant) -> String:
	if typeof(v) == TYPE_OBJECT and v != null:
		return _object_class(v)
	return _type_name(typeof(v))

const _VALUE_REPR_DEFAULT_LIMIT := 800

static func value_repr(v: Variant) -> String:
	var s := var_to_str(v)
	if s.length() > _VALUE_REPR_DEFAULT_LIMIT:
		return s.substr(0, _VALUE_REPR_DEFAULT_LIMIT) + "…(value_repr truncated at %d chars; use --json for the full result)" % _VALUE_REPR_DEFAULT_LIMIT
	return s
