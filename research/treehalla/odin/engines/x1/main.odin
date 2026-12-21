// Latchguard private MCP service, X1 (Odin + XSB Prolog, isolated process).
//
// The service keeps all trusted JSON, protocol, policy and catalog checks in
// Odin (the same core as O0). The policy decision is delegated to a fixed
// trusted XSB predicate in a separate process. Untrusted strings are passed as
// integer byte-code lists in a request term, never as XSB source.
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

SERVER_NAME :: "latchguard-x1"
MAX_LINE :: protocol.MAX_RPC_LINE
ENGINE_TIMEOUT :: 5 * time.Second
MAX_ENGINE_OUTPUT :: 4096

PERMIT_MARKER :: "latchguard_x1_permit"
DENY_MARKER :: "latchguard_x1_deny"

State :: enum {
	New,
	Initialized,
	Ready,
}

Engine_Verdict :: enum {
	Permit,
	Deny,
	Unavailable,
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
// Engine boundary (XSB isolated process)
// ---------------------------------------------------------------------------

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

// Reads a stream until EOF, bounded by limit bytes and the deadline.
read_stream_deadline :: proc(fd: linux.Fd, deadline: time.Tick, limit: int, allocator: mem.Allocator) -> ([]byte, bool) {
	buf := make([dynamic]byte, allocator)
	chunk: [1024]byte
	for {
		events, ready := wait_fd(fd, {.IN}, deadline)
		if !ready {
			return nil, false
		}
		if .NVAL in events {
			return nil, false
		}
		if .IN in events || .HUP in events {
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
		} else if .ERR in events {
			return nil, false
		}
	}
}

// Serializes the allow list and request as integer byte-code lists. Only
// digits, commas, brackets and fixed punctuation are emitted, so untrusted
// strings cannot contribute XSB syntax.
request_term :: proc(allow: []string, command: string, allocator: mem.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "request([")
	for i in 0 ..< len(command) {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "%d", command[i])
	}
	strings.write_string(&b, "], [")
	for entry, index in allow {
		if index > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_byte(&b, '[')
		for i in 0 ..< len(entry) {
			if i > 0 {
				strings.write_byte(&b, ',')
			}
			fmt.sbprintf(&b, "%d", entry[i])
		}
		strings.write_byte(&b, ']')
	}
	strings.write_string(&b, "]).\n")
	return strings.to_string(b)
}

temp_sequence: u64 = 0

// Runs one isolated XSB process and returns its strict verdict.
authorize_with_xsb :: proc(executable: string, allow: []string, command: string, allocator: mem.Allocator) -> Engine_Verdict {
	root := lgcore.install_root(executable)
	program_path := strings.concatenate({root, "/prolog/policy.pl"}, allocator)
	// Read the trusted predicate from the plugin root, then run it from a
	// private temp directory. XSB may write a .xwam compile artifact next to
	// the consulted file; that write must never touch the plugin root.
	program_bytes, program_ok := lgcore.read_regular_bounded(program_path, lgcore.MAX_POLICY_BYTES, allocator)
	if !program_ok || !lgcore.utf8_valid(program_bytes) {
		return .Unavailable
	}

	tmp_base := os.get_env("TMPDIR", allocator)
	if len(tmp_base) == 0 || tmp_base[0] != '/' {
		tmp_base = "/tmp"
	}
	temp_sequence += 1
	dir_builder := strings.builder_make(allocator)
	fmt.sbprintf(&dir_builder, "%s/latchguard-x1-%d-%d", tmp_base, os.get_pid(), temp_sequence)
	dir := strings.to_string(dir_builder)
	if os.make_directory(dir, os.Permissions{.Read_User, .Write_User, .Execute_User}) != nil {
		return .Unavailable
	}
	defer _ = os.remove_all(dir)

	program_dest := strings.concatenate({dir, "/policy.pl"}, allocator)
	if os.write_entire_file_from_bytes(program_dest, program_bytes, os.Permissions{.Read_User, .Write_User}) != nil {
		return .Unavailable
	}
	data_path := strings.concatenate({dir, "/request.pl"}, allocator)
	term := request_term(allow, command, allocator)
	if os.write_entire_file_from_string(data_path, term, os.Permissions{.Read_User, .Write_User}) != nil {
		return .Unavailable
	}

	// XSB's launcher uses config.guess, which fails on a relative TMPDIR.
	// Pass the already-validated absolute temp base in the child environment.
	env_list, env_err := os.environ(allocator)
	if env_err != nil {
		return .Unavailable
	}
	child_env := make([dynamic]string, allocator)
	for item in env_list {
		if !strings.has_prefix(item, "TMPDIR=") {
			append(&child_env, item)
		}
	}
	append(&child_env, strings.concatenate({"TMPDIR=", tmp_base}, allocator))

	out_r, out_w, pipe_err := os.pipe()
	if pipe_err != nil {
		return .Unavailable
	}
	goal := "consult('policy.pl'), latchguard_main('request.pl')."
	process, start_err := os.process_start(os.Process_Desc{
		working_dir = dir,
		command     = []string{"xsb", "--nobanner", "--quietload", "--noprompt", "-e", goal},
		env         = child_env[:],
		stdin       = nil,
		stdout      = out_w,
		stderr      = nil,
	})
	os.close(out_w)
	if start_err != nil {
		os.close(out_r)
		return .Unavailable
	}

	reaped := false
	defer if !reaped {
		_ = os.process_kill(process)
		_, _ = os.process_wait(process)
	}

	deadline := time.tick_add(time.tick_now(), ENGINE_TIMEOUT)
	read_fd := linux.Fd(os.fd(out_r))
	output, read_ok := read_stream_deadline(read_fd, deadline, MAX_ENGINE_OUTPUT, allocator)
	os.close(out_r)
	if !read_ok {
		return .Unavailable
	}

	wait_ms, have_time := remaining_ms(deadline)
	if !have_time {
		return .Unavailable
	}
	state, wait_err := os.process_wait(process, time.Duration(i64(wait_ms) * 1_000_000))
	reaped = true
	if wait_err != nil || !state.exited || !state.success {
		if wait_err != nil {
			_ = os.process_kill(process)
			_, _ = os.process_wait(process)
		}
		return .Unavailable
	}

	text := string(output)
	if text == PERMIT_MARKER + "\n" {
		return .Permit
	}
	if text == DENY_MARKER + "\n" {
		return .Deny
	}
	return .Unavailable
}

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

	state := State.New
	reader := Line_Reader{pending = make([dynamic]byte)}
	defer delete(reader.pending)

	for {
		line, status := read_line(&reader, context.temp_allocator)
		if status == .Eof {
			return
		}
		if status != .Ok {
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
			if state == .Initialized && method == "notifications/initialized" {
				state = .Ready
			}
			free_all(context.temp_allocator)
			continue
		}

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
	// Only an exact allowed entry (at most 128 bytes) can ever match.
	if tool_name != "Bash" || !has_command || len(command) > lgcore.MAX_ENTRY_LEN {
		protocol.deny_result(reply, id, lgcore.scope_message(policy.allow))
		return
	}
	verdict := authorize_with_xsb(executable, policy.allow, command, context.temp_allocator)
	switch verdict {
	case .Permit:
		protocol.permit_result(reply, id)
	case .Deny:
		protocol.deny_result(reply, id, lgcore.scope_message(policy.allow))
	case .Unavailable:
		protocol.error_result(reply, id, -32603, "authorization unavailable")
	}
}
