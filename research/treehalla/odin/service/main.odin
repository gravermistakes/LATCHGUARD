// Latchguard private MCP service, Odin experimental implementation (O0).
//
// Reads a JSON-RPC request line, re-reads and re-validates <install root>/policy.json
// for every authorization decision, and answers over stdio. It never executes
// the proposed command and opens no network listener.
package main

import "core:fmt"
import "core:io"
import "core:mem"
import "core:os"
import "core:strings"
import lgcore "../core"
import protocol "../protocol"

SERVER_NAME :: "latchguard-odin"
MAX_LINE :: protocol.MAX_RPC_LINE

State :: enum {
	New,
	Initialized,
	Ready,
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
		// Look for a complete line in pending.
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

main :: proc() {
	// The executable path lives for the whole process, so it is not taken from
	// the per-request temporary allocator that is reset after every line.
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
				handle_call(&reply, id_value, params, has_params, executable, exe_ok)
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
	if lgcore.policy_permits(policy, tool_name, has_command, command) {
		protocol.permit_result(reply, id)
	} else {
		protocol.deny_result(reply, id, lgcore.scope_message(policy.allow))
	}
}
