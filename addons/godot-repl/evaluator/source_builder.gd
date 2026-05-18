# Pure functions: classify GDScript lines into persistent declarations vs
# per-call body, apply last-line auto-return heuristic, and assemble the
# full session script source.
extends RefCounted
class_name GodotReplSourceBuilder

const _DECL_KEYWORDS := ["var ", "const ", "func ", "class ", "signal ", "enum ", "static "]
const _STMT_KEYWORDS := [
	"var", "const", "return", "if", "elif", "else", "for", "while", "match",
	"func", "class", "signal", "enum", "static", "pass", "break", "continue",
	"await", "yield", "@",
]

# Lazily-initialized cached regex for extract_declared_var_names. Avoids
# re-compiling the same pattern on every call.
static var _var_name_regex: RegEx

static func _get_var_name_regex() -> RegEx:
	if _var_name_regex == null:
		_var_name_regex = RegEx.new()
		_var_name_regex.compile("^var\\s+([a-zA-Z_][a-zA-Z0-9_]*)")
	return _var_name_regex

static func classify(code: String) -> Dictionary:
	var declarations := PackedStringArray()
	var body := PackedStringArray()
	var lines := code.split("\n", false)
	var i := 0
	while i < lines.size():
		var line: String = lines[i]
		if _is_top_level_declaration_start(line):
			declarations.append(line)
			i += 1
			while i < lines.size() and _is_indented_or_blank(lines[i]):
				declarations.append(lines[i])
				i += 1
		else:
			body.append(line)
			i += 1
	return {"declarations": declarations, "body": body}

static func _is_top_level_declaration_start(line: String) -> bool:
	if line.length() == 0 or line[0] == "\t" or line[0] == " ":
		return false
	for kw in _DECL_KEYWORDS:
		if line.begins_with(kw):
			return true
	return false

static func _is_indented_or_blank(line: String) -> bool:
	if line.strip_edges() == "":
		return true
	return line[0] == "\t" or line[0] == " "

static func apply_auto_return(body: PackedStringArray) -> PackedStringArray:
	var result := body.duplicate()
	var last_idx := _find_last_non_comment_non_empty(result)
	if last_idx < 0:
		return result
	var line: String = result[last_idx]
	if _is_returnable_expression(line):
		result[last_idx] = "return " + line.strip_edges(false, true)
	return result

static func _find_last_non_comment_non_empty(lines: PackedStringArray) -> int:
	var i := lines.size() - 1
	while i >= 0:
		var stripped: String = lines[i].strip_edges()
		if stripped != "" and not stripped.begins_with("#"):
			return i
		i -= 1
	return -1

static func _is_returnable_expression(line: String) -> bool:
	var stripped: String = line.strip_edges()
	if stripped == "":
		return false
	if stripped.begins_with("#"):
		return false
	var first_token := _first_token(stripped)
	if first_token in _STMT_KEYWORDS:
		return false
	if _has_top_level_bare_assignment(stripped):
		return false
	return true

static func _first_token(line: String) -> String:
	var end := 0
	while end < line.length():
		var c: String = line[end]
		if c == " " or c == "\t" or c == "(" or c == ":":
			break
		end += 1
	return line.substr(0, end)

static func _has_top_level_bare_assignment(line: String) -> bool:
	# State machine: scan tokens, track ()/[]/{} nesting and string state.
	# Returns true iff a `=` exists at depth 0 outside strings, that IS an
	# assignment (bare = or composite +=, -=, *=, /=, %=) — NOT comparison
	# == != <= >=.
	var depth := 0
	var in_str := false
	var str_quote := ""
	var i := 0
	while i < line.length():
		var c: String = line[i]
		if in_str:
			if c == "\\" and i + 1 < line.length():
				i += 2
				continue
			if c == str_quote:
				in_str = false
			i += 1
			continue
		if c == '"' or c == "'":
			in_str = true
			str_quote = c
			i += 1
			continue
		if c == "(" or c == "[" or c == "{":
			depth += 1
			i += 1
			continue
		if c == ")" or c == "]" or c == "}":
			depth -= 1
			i += 1
			continue
		if c == "=" and depth == 0:
			var prev := line[i - 1] if i > 0 else " "
			var next := line[i + 1] if i + 1 < line.length() else " "
			# Composite assignment (+= -= *= /= %=) — IS assignment, return true.
			if prev in ["+", "-", "*", "/", "%"]:
				return true
			# Comparison: prev is ! < > = (the second = of ==) — not assignment.
			if prev in ["!", "<", ">", "="]:
				i += 1
				continue
			# == coming up: skip both.
			if next == "=":
				i += 2
				continue
			# Bare = at top level → assignment.
			return true
		i += 1
	return false

static func assemble(declarations: PackedStringArray, body: PackedStringArray, eval_method_name: String) -> String:
	var out := "extends RefCounted\n\n"
	for d in declarations:
		out += d + "\n"
	out += "\nfunc " + eval_method_name + "() -> Variant:\n"
	if body.size() == 0:
		out += "\treturn null\n"
		return out
	for line in body:
		if line.strip_edges() == "":
			out += "\n"
		else:
			out += "\t" + line + "\n"
	return out

# Number of preamble lines BEFORE the first body line in the synthesized script.
# Layout (1-indexed):
#   line 1            = "extends RefCounted"
#   line 2            = blank
#   line 3..2+N       = declarations (N = decl_line_count)
#   line 3+N          = blank (the "\n" prefix on the func decl)
#   line 4+N          = "func _eval_K() -> Variant:"
#   line 5+N          = body[0]
# So body[i] sits at synthesized line `5 + N + i`, and to map a synthesized
# line back to a user-body line you subtract `4 + N`.
static func body_synth_offset(decl_line_count: int) -> int:
	return 4 + decl_line_count

# Map a synthesized-script line number to a user-facing line number.
# Returns -1 for preamble lines that have no user-side equivalent (extends,
# blank lines, the synthesized func header).
# NOTE: user_line is approximate — `_build_var_init_prefix` may inject extra
# body lines before the user's actual body, so a body diagnostic could land
# 1-2 lines off. Better than reporting the raw synth line, which agents read
# as their own file's line and then can't find.
static func map_synth_line_to_user_line(synth_line: int, decl_line_count: int) -> int:
	if synth_line <= 0:
		return -1
	# Preamble: lines 1 (extends) and 2 (blank).
	if synth_line <= 2:
		return -1
	# Declaration block: lines 3..2+N map to user decl lines 1..N.
	if synth_line <= 2 + decl_line_count:
		return synth_line - 2
	var body_first_synth := 5 + decl_line_count
	# Blank between decls and func header (line 3+N), or func header itself
	# (line 4+N). No user equivalent.
	if synth_line < body_first_synth:
		return -1
	# Body line.
	return synth_line - body_synth_offset(decl_line_count)

static func extract_declared_var_names(declarations: PackedStringArray) -> PackedStringArray:
	var names := PackedStringArray()
	var re := _get_var_name_regex()
	for line in declarations:
		var m := re.search(line)
		if m:
			names.append(m.get_string(1))
	return names
