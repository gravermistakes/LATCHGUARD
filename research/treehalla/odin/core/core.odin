// Latchguard authorization core, Odin experimental implementation (O0).
//
// Mirrors the v0.2.0 contract of latchguard-core: strict JSON, an exact
// operator allow list, a policy loaded from the installation root for every
// decision, and fail-closed validation. No shell parsing, no execution.
package lgcore

import "core:fmt"
import "core:io"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"

SCOPE_PREFIX :: "LATCHGUARD: outside authorized scope."
UNAVAILABLE :: "LATCHGUARD: authorization unavailable. The operator policy could not be read, parsed or validated. No command is authorized."
POLICY_VERSION :: i64(1)
MAX_ENTRIES :: 64
MAX_ENTRY_LEN :: 128
MAX_POLICY_BYTES :: 65536
NOTICE_HEAD :: "Latchguard restricts executable tool calls. Authorized:"
NOTICE_TAIL :: " Ask the operator for expanded scope."
MAX_QUOTED_ENTRIES :: 8
JSON_MAX_DEPTH :: 128

// ---------------------------------------------------------------------------
// Strict UTF-8 (RFC 3629): no overlong forms, no surrogates, nothing above
// U+10FFFF. Equivalent to Rust's std::str::from_utf8.
// ---------------------------------------------------------------------------

utf8_valid :: proc(bytes: []byte) -> bool {
	i := 0
	for i < len(bytes) {
		b := bytes[i]
		if b < 0x80 {
			i += 1
			continue
		}
		switch {
		case b >= 0xC2 && b <= 0xDF:
			if i + 1 >= len(bytes) {
				return false
			}
			if bytes[i + 1] < 0x80 || bytes[i + 1] > 0xBF {
				return false
			}
			i += 2
		case b >= 0xE0 && b <= 0xEF:
			if i + 2 >= len(bytes) {
				return false
			}
			b1 := bytes[i + 1]
			b2 := bytes[i + 2]
			switch b {
			case 0xE0:
				if b1 < 0xA0 || b1 > 0xBF {
					return false
				}
			case 0xED:
				if b1 < 0x80 || b1 > 0x9F {
					return false
				}
			case:
				if b1 < 0x80 || b1 > 0xBF {
					return false
				}
			}
			if b2 < 0x80 || b2 > 0xBF {
				return false
			}
			i += 3
		case b >= 0xF0 && b <= 0xF4:
			if i + 3 >= len(bytes) {
				return false
			}
			b1 := bytes[i + 1]
			b2 := bytes[i + 2]
			b3 := bytes[i + 3]
			switch b {
			case 0xF0:
				if b1 < 0x90 || b1 > 0xBF {
					return false
				}
			case 0xF4:
				if b1 < 0x80 || b1 > 0x8F {
					return false
				}
			case:
				if b1 < 0x80 || b1 > 0xBF {
					return false
				}
			}
			if b2 < 0x80 || b2 > 0xBF || b3 < 0x80 || b3 > 0xBF {
				return false
			}
			i += 4
		case:
			return false
		}
	}
	return true
}

utf8_encode :: proc(cp: u32, out: []byte) -> int {
	if cp < 0x80 {
		out[0] = byte(cp)
		return 1
	} else if cp < 0x800 {
		out[0] = byte(0xC0 | (cp >> 6))
		out[1] = byte(0x80 | (cp & 0x3F))
		return 2
	} else if cp < 0x10000 {
		out[0] = byte(0xE0 | (cp >> 12))
		out[1] = byte(0x80 | ((cp >> 6) & 0x3F))
		out[2] = byte(0x80 | (cp & 0x3F))
		return 3
	} else {
		out[0] = byte(0xF0 | (cp >> 18))
		out[1] = byte(0x80 | ((cp >> 12) & 0x3F))
		out[2] = byte(0x80 | ((cp >> 6) & 0x3F))
		out[3] = byte(0x80 | (cp & 0x3F))
		return 4
	}
}

// ---------------------------------------------------------------------------
// Strict JSON (RFC 8259). Duplicate object keys are rejected everywhere:
// an ambiguous document never reaches an authorization decision.
// ---------------------------------------------------------------------------

Json_Kind :: enum {
	Null,
	Bool,
	Number,
	String,
	Array,
	Object,
}

Json_Member :: struct {
	key:   string,
	value: Json_Value,
}

Json_Value :: struct {
	kind:         Json_Kind,
	bool_value:   bool,
	number_raw:   string,
	int_value:    i64,
	int_ok:       bool,
	string_value: string,
	array:        []Json_Value,
	object:       []Json_Member,
}

Json_Parser :: struct {
	s:         string,
	pos:       int,
	depth:     int,
	allocator: mem.Allocator,
}

skip_ws :: proc(p: ^Json_Parser) {
	for p.pos < len(p.s) {
		switch p.s[p.pos] {
		case ' ', '\t', '\n', '\r':
			p.pos += 1
		case:
			return
		}
	}
}

hex_value :: proc(c: byte) -> (u32, bool) {
	switch c {
	case '0'..='9':
		return u32(c - '0'), true
	case 'a'..='f':
		return u32(c - 'a' + 10), true
	case 'A'..='F':
		return u32(c - 'A' + 10), true
	}
	return 0, false
}

read_hex4 :: proc(p: ^Json_Parser) -> (u32, bool) {
	if p.pos + 4 > len(p.s) {
		return 0, false
	}
	value: u32 = 0
	for k in 0 ..< 4 {
		digit, ok := hex_value(p.s[p.pos + k])
		if !ok {
			return 0, false
		}
		value = (value << 4) | digit
	}
	p.pos += 4
	return value, true
}

parse_json_string :: proc(p: ^Json_Parser) -> (string, bool) {
	if p.pos >= len(p.s) || p.s[p.pos] != '"' {
		return "", false
	}
	p.pos += 1
	buf := make([dynamic]byte, p.allocator)
	defer delete(buf)
	encoded: [4]byte
	for {
		if p.pos >= len(p.s) {
			return "", false
		}
		c := p.s[p.pos]
		if c == '"' {
			p.pos += 1
			out := string(buf[:])
			if len(buf) == 0 {
				return "", true
			}
			return strings.clone(out, p.allocator), true
		}
		if c < 0x20 {
			return "", false
		}
		if c != '\\' {
			append(&buf, c)
			p.pos += 1
			continue
		}
		p.pos += 1
		if p.pos >= len(p.s) {
			return "", false
		}
		escape := p.s[p.pos]
		p.pos += 1
		switch escape {
		case '"':
			append(&buf, '"')
		case '\\':
			append(&buf, '\\')
		case '/':
			append(&buf, '/')
		case 'b':
			append(&buf, 0x08)
		case 'f':
			append(&buf, 0x0C)
		case 'n':
			append(&buf, '\n')
		case 'r':
			append(&buf, '\r')
		case 't':
			append(&buf, '\t')
		case 'u':
			unit, ok := read_hex4(p)
			if !ok {
				return "", false
			}
			cp := unit
			if unit >= 0xD800 && unit <= 0xDBFF {
				if p.pos + 2 > len(p.s) || p.s[p.pos] != '\\' || p.s[p.pos + 1] != 'u' {
					return "", false
				}
				p.pos += 2
				low, low_ok := read_hex4(p)
				if !low_ok || low < 0xDC00 || low > 0xDFFF {
					return "", false
				}
				cp = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
			} else if unit >= 0xDC00 && unit <= 0xDFFF {
				return "", false
			}
			n := utf8_encode(cp, encoded[:])
			for k in 0 ..< n {
				append(&buf, encoded[k])
			}
		case:
			return "", false
		}
	}
}

parse_json_number :: proc(p: ^Json_Parser) -> (Json_Value, bool) {
	start := p.pos
	if p.pos < len(p.s) && p.s[p.pos] == '-' {
		p.pos += 1
	}
	if p.pos >= len(p.s) {
		return {}, false
	}
	if p.s[p.pos] == '0' {
		p.pos += 1
	} else if p.s[p.pos] >= '1' && p.s[p.pos] <= '9' {
		p.pos += 1
		for p.pos < len(p.s) && p.s[p.pos] >= '0' && p.s[p.pos] <= '9' {
			p.pos += 1
		}
	} else {
		return {}, false
	}
	is_int := true
	if p.pos < len(p.s) && p.s[p.pos] == '.' {
		is_int = false
		p.pos += 1
		if p.pos >= len(p.s) || p.s[p.pos] < '0' || p.s[p.pos] > '9' {
			return {}, false
		}
		for p.pos < len(p.s) && p.s[p.pos] >= '0' && p.s[p.pos] <= '9' {
			p.pos += 1
		}
	}
	if p.pos < len(p.s) && (p.s[p.pos] == 'e' || p.s[p.pos] == 'E') {
		is_int = false
		p.pos += 1
		if p.pos < len(p.s) && (p.s[p.pos] == '+' || p.s[p.pos] == '-') {
			p.pos += 1
		}
		if p.pos >= len(p.s) || p.s[p.pos] < '0' || p.s[p.pos] > '9' {
			return {}, false
		}
		for p.pos < len(p.s) && p.s[p.pos] >= '0' && p.s[p.pos] <= '9' {
			p.pos += 1
		}
	}
	raw := p.s[start:p.pos]
	value := Json_Value {
		kind       = .Number,
		number_raw = raw,
	}
	if is_int {
		if parsed, ok := strconv.parse_i64(raw); ok {
			value.int_value = parsed
			value.int_ok = true
		}
	}
	return value, true
}

parse_json_value :: proc(p: ^Json_Parser) -> (Json_Value, bool) {
	skip_ws(p)
	if p.pos >= len(p.s) {
		return {}, false
	}
	c := p.s[p.pos]
	switch c {
	case '{':
		return parse_json_object(p)
	case '[':
		return parse_json_array(p)
	case '"':
		text, ok := parse_json_string(p)
		if !ok {
			return {}, false
		}
		return Json_Value{kind = .String, string_value = text}, true
	case 't':
		if p.pos + 4 <= len(p.s) && p.s[p.pos:p.pos + 4] == "true" {
			p.pos += 4
			return Json_Value{kind = .Bool, bool_value = true}, true
		}
		return {}, false
	case 'f':
		if p.pos + 5 <= len(p.s) && p.s[p.pos:p.pos + 5] == "false" {
			p.pos += 5
			return Json_Value{kind = .Bool, bool_value = false}, true
		}
		return {}, false
	case 'n':
		if p.pos + 4 <= len(p.s) && p.s[p.pos:p.pos + 4] == "null" {
			p.pos += 4
			return Json_Value{kind = .Null}, true
		}
		return {}, false
	case '-', '0'..='9':
		return parse_json_number(p)
	case:
		return {}, false
	}
}

parse_json_array :: proc(p: ^Json_Parser) -> (Json_Value, bool) {
	if p.depth >= JSON_MAX_DEPTH {
		return {}, false
	}
	p.depth += 1
	defer p.depth -= 1
	p.pos += 1 // '['
	// The returned array is owned by p.allocator and must outlive this call;
	// do not free it here.
	items := make([dynamic]Json_Value, p.allocator)
	skip_ws(p)
	if p.pos < len(p.s) && p.s[p.pos] == ']' {
		p.pos += 1
		return Json_Value{kind = .Array, array = items[:]}, true
	}
	for {
		item, ok := parse_json_value(p)
		if !ok {
			return {}, false
		}
		append(&items, item)
		skip_ws(p)
		if p.pos >= len(p.s) {
			return {}, false
		}
		switch p.s[p.pos] {
		case ',':
			p.pos += 1
		case ']':
			p.pos += 1
			return Json_Value{kind = .Array, array = items[:]}, true
		case:
			return {}, false
		}
	}
}

parse_json_object :: proc(p: ^Json_Parser) -> (Json_Value, bool) {
	if p.depth >= JSON_MAX_DEPTH {
		return {}, false
	}
	p.depth += 1
	defer p.depth -= 1
	p.pos += 1 // '{'
	// The returned object is owned by p.allocator and must outlive this call;
	// do not free it here.
	members := make([dynamic]Json_Member, p.allocator)
	// Hash set for duplicate-key detection keeps large objects O(n) instead
	// of scanning every previous member for each new key.
	seen := make(map[string]bool)
	defer delete(seen)
	skip_ws(p)
	if p.pos < len(p.s) && p.s[p.pos] == '}' {
		p.pos += 1
		return Json_Value{kind = .Object, object = members[:]}, true
	}
	for {
		skip_ws(p)
		key, key_ok := parse_json_string(p)
		if !key_ok {
			return {}, false
		}
		if _, exists := seen[key]; exists {
			return {}, false
		}
		seen[key] = true
		skip_ws(p)
		if p.pos >= len(p.s) || p.s[p.pos] != ':' {
			return {}, false
		}
		p.pos += 1
		value, value_ok := parse_json_value(p)
		if !value_ok {
			return {}, false
		}
		append(&members, Json_Member{key = key, value = value})
		skip_ws(p)
		if p.pos >= len(p.s) {
			return {}, false
		}
		switch p.s[p.pos] {
		case ',':
			p.pos += 1
		case '}':
			p.pos += 1
			return Json_Value{kind = .Object, object = members[:]}, true
		case:
			return {}, false
		}
	}
}

// Parses exactly one complete JSON value. Trailing non-whitespace is rejected.
// Invalid UTF-8 is rejected here so every caller validates the whole input.
json_parse :: proc(text: string, allocator := context.temp_allocator) -> (Json_Value, bool) {
	if !utf8_valid(transmute([]byte)text) {
		return {}, false
	}
	p := Json_Parser{s = text, allocator = allocator}
	value, ok := parse_json_value(&p)
	if !ok {
		return {}, false
	}
	skip_ws(&p)
	if p.pos != len(text) {
		return {}, false
	}
	return value, true
}

json_get :: proc(value: Json_Value, key: string) -> (Json_Value, bool) {
	if value.kind != .Object {
		return {}, false
	}
	for member in value.object {
		if member.key == key {
			return member.value, true
		}
	}
	return {}, false
}

json_has :: proc(value: Json_Value, key: string) -> bool {
	_, ok := json_get(value, key)
	return ok
}

write_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case 0x08:
			strings.write_string(b, `\b`)
		case 0x0C:
			strings.write_string(b, `\f`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case:
			if c < 0x20 {
				fmt.sbprintf(b, "\\u%04x", c)
			} else {
				strings.write_byte(b, c)
			}
		}
	}
	strings.write_byte(b, '"')
}

write_json_value :: proc(b: ^strings.Builder, value: Json_Value) {
	switch value.kind {
	case .Null:
		strings.write_string(b, "null")
	case .Bool:
		strings.write_string(b, "true" if value.bool_value else "false")
	case .Number:
		strings.write_string(b, value.number_raw)
	case .String:
		write_json_string(b, value.string_value)
	case .Array:
		strings.write_byte(b, '[')
		for item, i in value.array {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			write_json_value(b, item)
		}
		strings.write_byte(b, ']')
	case .Object:
		strings.write_byte(b, '{')
		for member, i in value.object {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			write_json_string(b, member.key)
			strings.write_byte(b, ':')
			write_json_value(b, member.value)
		}
		strings.write_byte(b, '}')
	}
}

// ---------------------------------------------------------------------------
// Authorization contract
// ---------------------------------------------------------------------------

Policy :: struct {
	allow: []string,
}

is_supported_command :: proc(command: string) -> bool {
	switch command {
	case "pwd", "git status", "git status --short":
		return true
	}
	if !strings.has_prefix(command, "printf ") {
		return false
	}
	token := command[len("printf "):]
	if len(token) == 0 {
		return false
	}
	for i in 0 ..< len(token) {
		c := token[i]
		ok := (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_'
		if !ok {
			return false
		}
	}
	return true
}

policy_parse :: proc(text: string, allocator := context.temp_allocator) -> (Policy, bool) {
	root, ok := json_parse(text, allocator)
	if !ok || root.kind != .Object {
		return {}, false
	}
	// Exactly two fields: version and allow.
	if len(root.object) != 2 {
		return {}, false
	}
	version_value, has_version := json_get(root, "version")
	allow_value, has_allow := json_get(root, "allow")
	if !has_version || !has_allow {
		return {}, false
	}
	if version_value.kind != .Number || !version_value.int_ok || version_value.int_value != POLICY_VERSION {
		return {}, false
	}
	if allow_value.kind != .Array {
		return {}, false
	}
	if len(allow_value.array) > MAX_ENTRIES {
		return {}, false
	}
	allow := make([]string, len(allow_value.array), allocator)
	for entry, i in allow_value.array {
		if entry.kind != .String {
			return {}, false
		}
		command := entry.string_value
		if len(command) > MAX_ENTRY_LEN {
			return {}, false
		}
		if !is_supported_command(command) {
			return {}, false
		}
		for j in 0 ..< i {
			if allow[j] == command {
				return {}, false
			}
		}
		allow[i] = command
	}
	return Policy{allow = allow}, true
}

// Exact, case-sensitive equality. Only the exact tool name "Bash" with a
// string command can be permitted.
policy_permits :: proc(policy: Policy, tool_name: string, has_command: bool, command: string) -> bool {
	if tool_name != "Bash" || !has_command {
		return false
	}
	for entry in policy.allow {
		if entry == command {
			return true
		}
	}
	return false
}

notice :: proc(allow: []string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, NOTICE_HEAD)
	if len(allow) == 0 {
		strings.write_string(&b, " none.")
	} else {
		strings.write_byte(&b, ' ')
		for entry, i in allow {
			if i > 0 {
				strings.write_string(&b, ", ")
			}
			strings.write_string(&b, entry)
		}
		strings.write_byte(&b, '.')
	}
	strings.write_string(&b, NOTICE_TAIL)
	return strings.to_string(b)
}

scope_message :: proc(allow: []string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, SCOPE_PREFIX)
	strings.write_string(&b, " Permitted: ")
	if len(allow) == 0 {
		strings.write_string(&b, "none.")
		return strings.to_string(b)
	}
	shown := min(len(allow), MAX_QUOTED_ENTRIES)
	for i in 0 ..< shown {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, allow[i])
	}
	if len(allow) > shown {
		fmt.sbprintf(&b, " (+%d more)", len(allow) - shown)
	}
	strings.write_byte(&b, '.')
	return strings.to_string(b)
}

// ---------------------------------------------------------------------------
// Filesystem and installation layout
// ---------------------------------------------------------------------------

// Reads at most `limit` bytes of a regular file. Nonregular files are rejected
// before open, and again with fstat on the opened descriptor. One byte past the
// limit rejects the whole read, so a growing file cannot exceed the bound.
read_regular_bounded :: proc(path: string, limit: int, allocator := context.temp_allocator) -> ([]byte, bool) {
	info, stat_err := os.stat(path, context.temp_allocator)
	if stat_err != nil || info.type != .Regular {
		return nil, false
	}
	// O_NONBLOCK prevents a path swapped to a FIFO after stat from blocking
	// open; fstat below rejects the nonregular descriptor.
	file, open_err := os.open(path, {.Read, .Non_Blocking})
	if open_err != nil {
		return nil, false
	}
	defer os.close(file)
	finfo, fstat_err := os.fstat(file, context.temp_allocator)
	if fstat_err != nil || finfo.type != .Regular {
		return nil, false
	}
	buf := make([]byte, limit + 1, allocator)
	total := 0
	for total <= limit {
		n, read_err := os.read(file, buf[total:])
		total += n
		if read_err != nil {
			if read_err == io.Error.EOF {
				break
			}
			return nil, false
		}
		if n == 0 {
			break
		}
		if total > limit {
			return nil, false
		}
	}
	if total > limit {
		return nil, false
	}
	return buf[:total], true
}

path_dirname :: proc(path: string) -> string {
	index := strings.last_index_byte(path, '/')
	if index < 0 {
		return "."
	}
	if index == 0 {
		return "/"
	}
	return path[:index]
}

path_basename :: proc(path: string) -> string {
	index := strings.last_index_byte(path, '/')
	if index < 0 {
		return path
	}
	return path[index + 1:]
}

// Same layout rule as the Rust service:
//   <root>/bin/<binary>                 -> <root>
//   <root>/target/debug|release/<bin>   -> <root>
//   any other directory                 -> the executable's directory
install_root :: proc(executable: string) -> string {
	directory := path_dirname(executable)
	name := path_basename(directory)
	parent := path_dirname(directory)
	target := path_basename(parent) == "target"
	switch name {
	case "bin":
		return parent
	case "debug", "release":
		if target {
			return path_dirname(parent)
		}
	}
	return directory
}

load_policy_for_exe :: proc(executable: string, allocator := context.temp_allocator) -> (Policy, bool) {
	root := install_root(executable)
	path := strings.concatenate({root, "/policy.json"}, allocator)
	bytes, ok := read_regular_bounded(path, MAX_POLICY_BYTES, allocator)
	if !ok {
		return {}, false
	}
	if !utf8_valid(bytes) {
		return {}, false
	}
	return policy_parse(string(bytes), allocator)
}

// Directory of the running executable, resolved through /proc/self/exe by the
// standard library, never through the current working directory.
executable_path :: proc(allocator := context.temp_allocator) -> (string, bool) {
	path, err := os.get_executable_path(allocator)
	if err != nil || len(path) == 0 {
		return "", false
	}
	return path, true
}
