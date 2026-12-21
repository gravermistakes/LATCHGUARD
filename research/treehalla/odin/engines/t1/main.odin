// Latchguard private MCP service, Odin enforcement with an isolated Trealla
// Prolog policy engine (T1).
//
// The service keeps the O0 strict JSON, policy validation, scope disclosure and
// MCP protocol behavior. It consults the trusted Trealla program
// <install root>/prolog/policy.pl for the exact literal membership decision.
// Each authorization spawns `tpl` directly (never through a shell), passes a
// fixed hex-encoded data protocol on stdin, and accepts only an exact marker
// line on stdout. Any engine error, timeout or unexpected output is reported as
// authorization unavailable. The proposed command is never executed.
package main

import "core:fmt"
import "core:io"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:time"
import lgcore "../../core"
import protocol "../../protocol"

SERVER_NAME :: "latchguard-odin-t1"
MAX_LINE :: protocol.MAX_RPC_LINE
ENGINE_TIMEOUT :: 4 * time.Second
ENGINE_OUTPUT_LIMIT :: 1024
PROLOG_LIMIT :: 65536
HEX_DIGITS :: "0123456789abcdef"

State :: enum {
	New,
	Initialized,
	Ready,
}

Engine_Verdict :: enum {
	Permitted,
	Denied,
	Unavailable,
}

Engine_Config :: struct {
	program_path: string,
}

// Engine interface (SPEC section 10):
//   engine_initialize(trusted_engine_configuration)
//   engine_authorize(validated_policy, validated_request)
//   engine_reset_request_state()
//   engine_shutdown()
// The isolated engine is a fresh `tpl` process per decision, so request state
// cannot persist across decisions.

engine_initialize :: proc(executable: string, allocator: mem.Allocator) -> (Engine_Config, bool) {
	if len(executable) == 0 {
		return {}, false
	}
	root := lgcore.install_root(executable)
	program_path := strings.concatenate({root, "/prolog/policy.pl"}, allocator)
	_, ok := lgcore.read_regular_bounded(program_path, PROLOG_LIMIT, allocator)
	if !ok {
		return {}, false
	}
	return Engine_Config{program_path = program_path}, true
}

engine_reset_request_state :: proc() {
	// No state is retained between requests.
}

engine_shutdown :: proc() {
	// The isolated process exits (and is reaped) after each decision.
}

append_hex :: proc(b: ^strings.Builder, text: string) {
	hex_digits := HEX_DIGITS
	for i in 0 ..< len(text) {
		value := text[i]
		strings.write_byte(b, hex_digits[value >> 4])
		strings.write_byte(b, hex_digits[value & 0x0F])
	}
}

build_engine_input :: proc(allow: []string, command: string, allocator: mem.Allocator) -> string {
	b := strings.builder_make(allocator)
	fmt.sbprintf(&b, "%d\n", len(allow))
	for entry in allow {
		append_hex(&b, entry)
		strings.write_byte(&b, '\n')
	}
	append_hex(&b, command)
	strings.write_byte(&b, '\n')
	return strings.to_string(b)
}

// Remaining time until the shared deadline, in milliseconds, rounded up.
remaining_ms :: proc(deadline: time.Tick) -> (i32, bool) {
	remaining := time.tick_diff(time.tick_now(), deadline)
	if remaining <= 0 {
		return 0, false
	}
	ms := (i64(remaining) + 999_999) / 1_000_000
	if ms > 0x7FFFFFFF {
		ms = 0x7FFFFFFF
	}
	if ms < 1 {
		ms = 1
	}
	return i32(ms), true
}

wait_fd :: proc(fd: linux.Fd, events: linux.Fd_Poll_Events, deadline: time.Tick) -> (linux.Fd_Poll_Events, bool) {
	fds := [1]linux.Poll_Fd{linux.Poll_Fd{fd = fd, events = events}}
	for {
		ms, ok := remaining_ms(deadline)
		if !ok {
			return {}, false
		}
		n, errno := linux.poll(fds[:], ms)
		if errno == .EINTR {
			continue
		}
		if errno != .NONE || n <= 0 {
			return {}, false
		}
		return fds[0].revents, true
	}
}

// Writes all bytes to the engine's stdin within the deadline.
write_all_deadline :: proc(fd: linux.Fd, data: []byte, deadline: time.Tick) -> bool {
	offset := 0
	for offset < len(data) {
		revents, ready := wait_fd(fd, {.OUT}, deadline)
		if !ready || .ERR in revents || .HUP in revents || .NVAL in revents {
			return false
		}
		chunk := data[offset:]
		if len(chunk) > 4096 {
			chunk = chunk[:4096]
		}
		n, errno := linux.write(fd, chunk)
		if errno == .EINTR {
			continue
		}
		if errno != .NONE || n <= 0 {
			return false
		}
		offset += n
	}
	return true
}

// Reads the engine's stdout to EOF, bounded by limit bytes.
read_stdout_deadline :: proc(fd: linux.Fd, deadline: time.Tick, limit: int, allocator: mem.Allocator) -> ([]byte, bool) {
	buf := make([dynamic]byte, allocator)
	chunk: [1024]byte
	for {
		revents, ready := wait_fd(fd, {.IN}, deadline)
		if !ready {
			return nil, false
		}
		if .NVAL in revents {
			return nil, false
		}
		if .IN in revents || .HUP in revents {
			n, errno := linux.read(fd, chunk[:])
			if errno == .EINTR {
				continue
			}
			if errno != .NONE {
				return nil, false
			}
			if n == 0 {
				out := make([]byte, len(buf), allocator)
				copy(out, buf[:])
				return out, true
			}
			if len(buf) + n > limit {
				return nil, false
			}
			append(&buf, ..chunk[:n])
			continue
		}
		if .ERR in revents {
			return nil, false
		}
	}
}

engine_authorize :: proc(
	config: Engine_Config,
	allow: []string,
	command: string,
	allocator: mem.Allocator,
) -> Engine_Verdict {
	input := build_engine_input(allow, command, allocator)
	in_r, in_w, in_err := os.pipe()
	if in_err != nil {
		return .Unavailable
	}
	out_r, out_w, out_err := os.pipe()
	if out_err != nil {
		os.close(in_r)
		os.close(in_w)
		return .Unavailable
	}
	process, start_err := os.process_start(os.Process_Desc{
		command = []string{"tpl", "-q", "-f", "-g", "main", config.program_path},
		stdin   = in_r,
		stdout  = out_w,
		stderr  = nil,
	})
	// The parent keeps only the write end of the input pipe and the read end
	// of the output pipe.
	os.close(in_r)
	os.close(out_w)
	if start_err != nil {
		os.close(in_w)
		os.close(out_r)
		return .Unavailable
	}

	deadline := time.tick_add(time.tick_now(), ENGINE_TIMEOUT)
	verdict := Engine_Verdict.Unavailable
	in_closed := false

	if write_all_deadline(linux.Fd(os.fd(in_w)), transmute([]byte)input, deadline) {
		os.close(in_w)
		in_closed = true
		if data, ok := read_stdout_deadline(linux.Fd(os.fd(out_r)), deadline, ENGINE_OUTPUT_LIMIT, allocator); ok {
			text := string(data)
			if text == "LATCHGUARD:PERMIT\n" {
				verdict = .Permitted
			} else if text == "LATCHGUARD:DENY\n" {
				verdict = .Denied
			}
		}
	}

	if !in_closed {
		os.close(in_w)
	}
	os.close(out_r)
	_ = os.process_kill(process)
	_, _ = os.process_wait(process)
	return verdict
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
	defer engine_shutdown()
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

	verdict := Engine_Verdict.Denied
	if tool_name == "Bash" && has_command && len(command) <= lgcore.MAX_ENTRY_LEN {
		config, config_ok := engine_initialize(executable, context.temp_allocator)
		if !config_ok {
			protocol.error_result(reply, id, -32603, "authorization unavailable")
			return
		}
		verdict = engine_authorize(config, policy.allow, command, context.temp_allocator)
		engine_reset_request_state()
	}

	switch verdict {
	case .Permitted:
		protocol.permit_result(reply, id)
	case .Denied:
		protocol.deny_result(reply, id, lgcore.scope_message(policy.allow))
	case .Unavailable:
		protocol.error_result(reply, id, -32603, "authorization unavailable")
	}
}
