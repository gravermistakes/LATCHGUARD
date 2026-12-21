// Latchguard private MCP service, Odin enforcement + Souffle Datalog engine (D0).
//
// The service keeps the O0 strict JSON, policy validation, scope disclosure and
// MCP wire behavior. Policy evaluation is delegated to the pinned Souffle
// Datalog interpreter as an isolated subprocess (one fresh process per
// decision). The Datalog program is trusted and loaded from the installation
// root; allow entries and the request command are hex-encoded into facts files
// so agent-controlled strings are data, never Datalog source.
package main

import "core:fmt"
import "core:io"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import lgcore "../../core"
import protocol "../../protocol"

SERVER_NAME :: "latchguard-odin-datalog"
MAX_LINE :: protocol.MAX_RPC_LINE
ENGINE_TIMEOUT :: 5 * time.Second
MAX_ENGINE_OUTPUT :: 4096

State :: enum {
	New,
	Initialized,
	Ready,
}

Engine_Decision :: enum {
	Permit,
	Deny,
	Unavailable,
}

// Engine handle for the narrow interface required by SPECIFICATION.md section 10.
// Souffle is a fresh isolated process per authorize call, so no policy facts or
// engine state persist between requests.
Engine :: struct {
	root:     string,
	program:  string,
	sequence: u64,
}

write_all :: proc(file: ^os.File, data: []byte) -> bool {
	offset := 0
	for offset < len(data) {
		n, err := os.write(file, data[offset:])
		offset += n
		if err != nil {
			return false
		}
		if n == 0 {
			return false
		}
	}
	return true
}

// Sends one newline-terminated line to stdout.
send_line :: proc(b: ^strings.Builder) -> bool {
	strings.write_byte(b, '\n')
	data := transmute([]byte)strings.to_string(b^)
	return write_all(os.stdout, data)
}

// Reads one line (without the newline) from stdin, bounded by MAX_LINE.
// Returns .Ok, .Eof (clean end at a line boundary), .Overflow, or .Error.
Line_Status :: enum {
	Ok,
	Eof,
	Overflow,
	Error,
}

Line_Reader :: struct {
	pending: [dynamic]byte,
	eof:     bool,
}

read_line :: proc(reader: ^Line_Reader, allocator: mem.Allocator) -> (string, Line_Status) {
	chunk: [8192]byte
	for {
		index := -1
		for byte_value, i in reader.pending {
			if byte_value == '\n' {
				index = i
				break
			}
			if i >= MAX_LINE {
				return "", .Overflow
			}
		}
		if index >= 0 {
			if index > MAX_LINE {
				return "", .Overflow
			}
			line := strings.clone(string(reader.pending[:index]), allocator)
			remaining := len(reader.pending) - (index + 1)
			if remaining > 0 {
				copy(reader.pending[:remaining], reader.pending[index + 1:])
			}
			resize(&reader.pending, remaining)
			return line, .Ok
		}
		if len(reader.pending) > MAX_LINE {
			return "", .Overflow
		}
		if reader.eof {
			if len(reader.pending) == 0 {
				return "", .Eof
			}
			line := strings.clone(string(reader.pending[:]), allocator)
			clear(&reader.pending)
			return line, .Ok
		}
		// Read at most the remaining allowance plus one probe byte so an
		// oversized line is never consumed in large chunks past MAX_LINE.
		want := min(len(chunk), MAX_LINE + 1 - len(reader.pending))
		n, err := os.read(os.stdin, chunk[:want])
		if n > 0 {
			append(&reader.pending, ..chunk[:n])
		}
		if err != nil {
			if err == io.Error.EOF {
				reader.eof = true
				continue
			}
			return "", .Error
		}
		if n == 0 {
			reader.eof = true
		}
	}
}

// ---------------------------------------------------------------------------
// Datalog engine integration
// ---------------------------------------------------------------------------

hex_encode_into :: proc(b: ^strings.Builder, text: string) {
	hex := "0123456789abcdef"
	for i in 0 ..< len(text) {
		c := text[i]
		strings.write_byte(b, hex[c >> 4])
		strings.write_byte(b, hex[c & 0x0F])
	}
}

// initialize(trusted_engine_configuration): resolve and check the trusted
// Datalog program from the installation root.
engine_initialize :: proc(executable: string, allocator: mem.Allocator) -> (Engine, bool) {
	root := lgcore.install_root(executable)
	program := strings.concatenate({root, "/datalog/policy.dl"}, allocator)
	info, stat_err := os.stat(program, allocator)
	if stat_err != nil || info.type != .Regular {
		return {}, false
	}
	return Engine{root = root, program = program}, true
}

// reset_or_discard_request_state: every engine invocation uses a fresh private
// process and temporary directory; the directory is removed before returning.
engine_reset_or_discard_request_state :: proc(engine: ^Engine) {
	_ = engine
}

// shutdown: no long-lived child or engine resources exist between requests.
engine_shutdown :: proc(engine: ^Engine) {
	_ = engine
}

write_file_bounded :: proc(path: string, data: []byte) -> bool {
	file, open_err := os.open(path, {.Read, .Write, .Create, .Trunc}, os.perm_number(0o600))
	if open_err != nil {
		return false
	}
	write_ok := write_all(file, data)
	close_err := os.close(file)
	return write_ok && close_err == nil
}

write_allow_facts :: proc(path: string, allow: []string, allocator: mem.Allocator) -> bool {
	b := strings.builder_make(allocator)
	for entry in allow {
		strings.write_byte(&b, 'h')
		hex_encode_into(&b, entry)
		strings.write_byte(&b, '\n')
	}
	return write_file_bounded(path, transmute([]byte)strings.to_string(b))
}

write_request_facts :: proc(path: string, command: string, allocator: mem.Allocator) -> bool {
	b := strings.builder_make(allocator)
	strings.write_byte(&b, 'h')
	hex_encode_into(&b, command)
	strings.write_byte(&b, '\n')
	return write_file_bounded(path, transmute([]byte)strings.to_string(b))
}

expected_permit_line :: proc(command: string, allocator: mem.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_byte(&b, 'h')
	hex_encode_into(&b, command)
	strings.write_byte(&b, '\n')
	return strings.to_string(b)
}

// authorize(validated_policy, validated_request): returns Permit when the
// Datalog program derives permitted(request), Deny when the relation is empty,
// and Unavailable on any file, process, timeout or unexpected-output failure.
engine_authorize :: proc(
	engine: ^Engine,
	policy: lgcore.Policy,
	command: string,
	allocator: mem.Allocator,
) -> Engine_Decision {
	// No allow entry can exceed 128 bytes, so a longer command cannot match.
	if len(command) > lgcore.MAX_ENTRY_LEN {
		return .Deny
	}
	// Re-check the trusted program for every decision so removal fails closed.
	info, stat_err := os.stat(engine.program, allocator)
	if stat_err != nil || info.type != .Regular {
		return .Unavailable
	}

	tmp_base := os.get_env("TMPDIR", allocator)
	if len(tmp_base) == 0 || tmp_base[0] != '/' {
		tmp_base = "/tmp"
	}
	engine.sequence += 1
	dir_builder := strings.builder_make(allocator)
	fmt.sbprintf(
		&dir_builder,
		"%s/latchguard-d0-%d-%d-%d",
		tmp_base,
		os.get_pid(),
		engine.sequence,
		time.tick_now(),
	)
	tmp_root := strings.to_string(dir_builder)
	if mkdir_err := os.make_directory(tmp_root, os.perm_number(0o700)); mkdir_err != nil {
		return .Unavailable
	}
	defer os.remove_all(tmp_root)

	facts_dir := strings.concatenate({tmp_root, "/facts"}, allocator)
	out_dir := strings.concatenate({tmp_root, "/out"}, allocator)
	if mkdir_err := os.make_directory(facts_dir, os.perm_number(0o700)); mkdir_err != nil {
		return .Unavailable
	}
	if mkdir_err := os.make_directory(out_dir, os.perm_number(0o700)); mkdir_err != nil {
		return .Unavailable
	}
	allow_path := strings.concatenate({facts_dir, "/allow.facts"}, allocator)
	request_path := strings.concatenate({facts_dir, "/request.facts"}, allocator)
	if !write_allow_facts(allow_path, policy.allow, allocator) {
		return .Unavailable
	}
	if !write_request_facts(request_path, command, allocator) {
		return .Unavailable
	}

	// Spawn the pinned Souffle interpreter directly: no shell, bounded argv.
	process, start_err := os.process_start(os.Process_Desc{
		command = []string{"souffle", "-F", facts_dir, "-D", out_dir, engine.program},
		stdin   = nil,
		stdout  = nil,
		stderr  = nil,
	})
	if start_err != nil {
		return .Unavailable
	}
	wait_state, wait_err := os.process_wait(process, timeout = ENGINE_TIMEOUT)
	if wait_err != nil {
		if wait_err == os.General_Error.Timeout {
			_ = os.process_kill(process)
			_, _ = os.process_wait(process)
		}
		return .Unavailable
	}
	if !wait_state.exited || !wait_state.success || wait_state.exit_code != 0 {
		return .Unavailable
	}

	csv_path := strings.concatenate({out_dir, "/permitted.csv"}, allocator)
	data, read_ok := lgcore.read_regular_bounded(csv_path, MAX_ENGINE_OUTPUT, allocator)
	if !read_ok {
		return .Unavailable
	}
	if len(data) == 0 {
		return .Deny
	}
	expected := expected_permit_line(command, allocator)
	if len(data) == len(expected) && string(data) == expected {
		return .Permit
	}
	return .Unavailable
}

// ---------------------------------------------------------------------------
// MCP service loop (same protocol and policy behavior as O0)
// ---------------------------------------------------------------------------

main :: proc() {
	executable, exe_ok := lgcore.executable_path(context.allocator)

	// --scope: validate the policy through the same loader that decides requests.
	for arg, i in os.args {
		if i > 0 && arg == "--scope" {
			if exe_ok {
				if policy, ok := lgcore.load_policy_for_exe(executable); ok {
					fmt.println(lgcore.notice(policy.allow))
				} else {
					fmt.println(lgcore.UNAVAILABLE)
				}
			} else {
				fmt.println(lgcore.UNAVAILABLE)
			}
			return
		}
	}

	engine: Engine
	engine_ok := false
	if exe_ok {
		engine, engine_ok = engine_initialize(executable, context.allocator)
	}
	defer engine_shutdown(&engine)

	state := State.New
	reader := Line_Reader{pending = make([dynamic]byte)}
	defer delete(reader.pending)

	for {
		line, status := read_line(&reader, context.temp_allocator)
		if status == .Eof {
			return
		}
		if status != .Ok {
			// Malformed framing: close without any result frame.
			os.exit(1)
		}
		bytes := transmute([]byte)line
		if !lgcore.utf8_valid(bytes) {
			os.exit(1)
		}
		request, parsed := lgcore.json_parse(line, context.temp_allocator)
		if !parsed || request.kind != .Object {
			os.exit(1)
		}
		jsonrpc, has_jsonrpc := lgcore.json_get(request, "jsonrpc")
		method_value, has_method := lgcore.json_get(request, "method")
		if !has_jsonrpc || jsonrpc.kind != .String || jsonrpc.string_value != "2.0" {
			os.exit(1)
		}
		if !has_method || method_value.kind != .String {
			os.exit(1)
		}
		method := method_value.string_value
		id_value, has_id := lgcore.json_get(request, "id")

		if !has_id {
			// Notification. Only notifications/initialized changes state.
			if state == .Initialized && method == "notifications/initialized" {
				state = .Ready
			}
			free_all(context.temp_allocator)
			continue
		}

		// A request id must be a number or a string.
		if id_value.kind != .Number && id_value.kind != .String {
			os.exit(1)
		}
		params, has_params := lgcore.json_get(request, "params")
		reply := strings.builder_make(context.temp_allocator)

		switch state {
		case .New:
			if method != "initialize" || !has_params || params.kind != .Object {
				os.exit(1)
			}
			version, has_version := lgcore.json_get(params, "protocolVersion")
			capabilities, has_capabilities := lgcore.json_get(params, "capabilities")
			client_info, has_client := lgcore.json_get(params, "clientInfo")
			if !has_version || version.kind != .String || !has_capabilities || capabilities.kind != .Object {
				os.exit(1)
			}
			if !has_client || client_info.kind != .Object {
				os.exit(1)
			}
			client_name, has_name := lgcore.json_get(client_info, "name")
			client_version, has_ver := lgcore.json_get(client_info, "version")
			if !has_name || client_name.kind != .String || !has_ver || client_version.kind != .String {
				os.exit(1)
			}
			protocol.initialize_result(&reply, id_value, version.string_value, SERVER_NAME)
			state = .Initialized
		case .Initialized:
			// Requests are accepted only after notifications/initialized.
			os.exit(1)
		case .Ready:
			switch method {
			case "ping":
				strings.write_string(&reply, `{"jsonrpc":"2.0","id":`)
				protocol.write_id(&reply, id_value)
				strings.write_string(&reply, `,"result":{}}`)
			case "tools/list":
				protocol.tools_list_result(&reply, id_value)
			case "tools/call":
				handle_call(&reply, id_value, params, has_params, executable, exe_ok, &engine, engine_ok)
			case:
				protocol.error_result(&reply, id_value, -32601, "Method not found")
			}
		}

		ok := send_line(&reply)
		free_all(context.temp_allocator)
		if !ok {
			os.exit(1)
		}
	}
}

handle_call :: proc(
	reply: ^strings.Builder,
	id: lgcore.Json_Value,
	params: lgcore.Json_Value,
	has_params: bool,
	executable: string,
	exe_ok: bool,
	engine: ^Engine,
	engine_ok: bool,
) {
	name_ok := false
	if has_params && params.kind == .Object {
		name_value, has_name := lgcore.json_get(params, "name")
		name_ok = has_name && name_value.kind == .String && name_value.string_value == "authorize"
	}
	if !name_ok {
		protocol.error_result(reply, id, -32602, "tool not found")
		return
	}
	if !exe_ok {
		protocol.error_result(reply, id, -32603, "authorization unavailable")
		return
	}
	policy, policy_ok := lgcore.load_policy_for_exe(executable)
	if !policy_ok {
		protocol.error_result(reply, id, -32603, "authorization unavailable")
		return
	}
	arguments: lgcore.Json_Value
	if has_params {
		if arguments_value, has_arguments := lgcore.json_get(params, "arguments"); has_arguments {
			arguments = arguments_value
		}
	}
	tool_name := ""
	if arguments.kind == .Object {
		if tool_value, has_tool := lgcore.json_get(arguments, "tool_name"); has_tool && tool_value.kind == .String {
			tool_name = tool_value.string_value
		}
	}
	has_command := false
	command := ""
	if arguments.kind == .Object {
		if command_value, has := lgcore.json_get(arguments, "command"); has && command_value.kind == .String {
			has_command = true
			command = command_value.string_value
		}
	}

	// Only the exact Bash tool name with a string command is eligible for the
	// Datalog engine. Everything else denies without starting an engine.
	if tool_name != "Bash" || !has_command {
		protocol.deny_result(reply, id, lgcore.scope_message(policy.allow))
		return
	}
	if len(command) > lgcore.MAX_ENTRY_LEN {
		protocol.deny_result(reply, id, lgcore.scope_message(policy.allow))
		return
	}
	if !engine_ok {
		protocol.error_result(reply, id, -32603, "authorization unavailable")
		return
	}
	decision := engine_authorize(engine, policy, command, context.temp_allocator)
	engine_reset_or_discard_request_state(engine)
	switch decision {
	case .Permit:
		protocol.permit_result(reply, id)
	case .Deny:
		protocol.deny_result(reply, id, lgcore.scope_message(policy.allow))
	case .Unavailable:
		protocol.error_result(reply, id, -32603, "authorization unavailable")
	}
}
