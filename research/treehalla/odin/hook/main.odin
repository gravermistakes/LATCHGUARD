// Synchronous host adapter, Odin experimental implementation (O0).
//
// Reads at most 1 MiB of the host event, validates UTF-8 and JSON, spawns the
// adjacent private MCP service, and turns the reply into the documented hook
// output. Every failure path prints LATCHGUARD: authorization unavailable.
// and exits 2. A deadline of eight seconds covers spawn, handshake and call.
package main

import "core:io"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:time"
import lgcore "../core"
import protocol "../protocol"

MAX_EVENT_BYTES :: 1024 * 1024
CONSULT_TIMEOUT :: 8 * time.Second

Verdict_Kind :: enum {
	Unavailable,
	Permit,
	Deny,
}

Verdict :: struct {
	kind:   Verdict_Kind,
	reason: string,
}

// Reads standard input, stopping at MAX_EVENT_BYTES + 1 so an oversized event
// is rejected whole; a truncated prefix is never parsed.
read_event_bytes :: proc(allocator: mem.Allocator) -> ([]byte, bool) {
	raw := make([dynamic]byte, allocator)
	defer delete(raw)
	chunk: [8192]byte
	for len(raw) <= MAX_EVENT_BYTES {
		remaining := MAX_EVENT_BYTES + 1 - len(raw)
		want := min(len(chunk), remaining)
		n, err := os.read(os.stdin, chunk[:want])
		if n > 0 {
			append(&raw, ..chunk[:n])
		}
		if len(raw) > MAX_EVENT_BYTES {
			return nil, false
		}
		if err != nil {
			if err == io.Error.EOF {
				break
			}
			return nil, false
		}
		if n == 0 {
			break
		}
	}
	out := make([]byte, len(raw), allocator)
	copy(out, raw[:])
	return out, true
}

Event :: struct {
	hook_event_name: string,
	tool_name:       string,
	has_command:     bool,
	command:         lgcore.Json_Value,
}

parse_event :: proc(text: string, allocator: mem.Allocator) -> (Event, bool) {
	root, ok := lgcore.json_parse(text, allocator)
	if !ok || root.kind != .Object {
		return {}, false
	}
	hook_event, has_hook := lgcore.json_get(root, "hook_event_name")
	tool_name, has_tool := lgcore.json_get(root, "tool_name")
	tool_input, has_input := lgcore.json_get(root, "tool_input")
	if !has_hook || hook_event.kind != .String {
		return {}, false
	}
	if !has_tool || tool_name.kind != .String {
		return {}, false
	}
	if !has_input || tool_input.kind != .Object {
		return {}, false
	}
	event := Event {
		hook_event_name = hook_event.string_value,
		tool_name       = tool_name.string_value,
	}
	if command, has_command := lgcore.json_get(tool_input, "command"); has_command {
		event.has_command = true
		event.command = command
	}
	return event, true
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

// Waits until `fd` is ready for `events`, bounded by the deadline.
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

// Writes all bytes to a pipe, polling for space. Chunks stay at or below
// PIPE_BUF so a reported writable pipe accepts each chunk without blocking.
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

// Reads one newline-terminated line, bounded by limit bytes.
read_line_deadline :: proc(fd: linux.Fd, deadline: time.Tick, limit: int, allocator: mem.Allocator) -> (string, bool) {
	buf := make([dynamic]byte, allocator)
	defer delete(buf)
	chunk: [4096]byte
	for {
		revents, ready := wait_fd(fd, {.IN}, deadline)
		if !ready {
			return "", false
		}
		if .NVAL in revents {
			return "", false
		}
		// POLLHUP without data still allows a final read that returns 0.
		if .IN in revents || .HUP in revents {
			n, errno := linux.read(fd, chunk[:])
			if errno == .EINTR {
				continue
			}
			if errno != .NONE {
				return "", false
			}
			if n == 0 {
				return "", false
			}
			append(&buf, ..chunk[:n])
			newline_index := -1
			for b, i in buf {
				if b == '\n' {
					newline_index = i
					break
				}
				if i >= limit {
					return "", false
				}
			}
			if newline_index >= 0 {
				if newline_index > limit {
					return "", false
				}
				return strings.clone(string(buf[:newline_index]), allocator), true
			}
			if len(buf) > limit {
				return "", false
			}
		} else if .ERR in revents {
			return "", false
		}
	}
}

// Accepts exactly the documented denial object and returns its reason.
policy_denial :: proc(text: string, allocator: mem.Allocator) -> (string, bool) {
	body, ok := lgcore.json_parse(text, allocator)
	if !ok || body.kind != .Object || len(body.object) != 1 {
		return "", false
	}
	hook, has_hook := lgcore.json_get(body, "hookSpecificOutput")
	if !has_hook || hook.kind != .Object || len(hook.object) != 3 {
		return "", false
	}
	event_name, has_event := lgcore.json_get(hook, "hookEventName")
	decision, has_decision := lgcore.json_get(hook, "permissionDecision")
	reason, has_reason := lgcore.json_get(hook, "permissionDecisionReason")
	if !has_event || event_name.kind != .String || event_name.string_value != "PreToolUse" {
		return "", false
	}
	if !has_decision || decision.kind != .String || decision.string_value != "deny" {
		return "", false
	}
	if !has_reason || reason.kind != .String || !strings.has_prefix(reason.string_value, lgcore.SCOPE_PREFIX) {
		return "", false
	}
	return reason.string_value, true
}

// Validates one JSON-RPC response frame and returns its result object.
parse_response :: proc(line: string, expected_id: i64, allocator: mem.Allocator) -> (lgcore.Json_Value, bool) {
	message, ok := lgcore.json_parse(line, allocator)
	if !ok || message.kind != .Object {
		return {}, false
	}
	version, has_version := lgcore.json_get(message, "jsonrpc")
	if !has_version || version.kind != .String || version.string_value != "2.0" {
		return {}, false
	}
	if lgcore.json_has(message, "error") {
		return {}, false
	}
	id, has_id := lgcore.json_get(message, "id")
	if !has_id || id.kind != .Number || !id.int_ok || id.int_value != expected_id {
		return {}, false
	}
	result, has_result := lgcore.json_get(message, "result")
	if !has_result || result.kind != .Object {
		return {}, false
	}
	return result, true
}

validate_initialize :: proc(result: lgcore.Json_Value) -> bool {
	version, has_version := lgcore.json_get(result, "protocolVersion")
	capabilities, has_capabilities := lgcore.json_get(result, "capabilities")
	server_info, has_server := lgcore.json_get(result, "serverInfo")
	if !has_version || version.kind != .String || !protocol.version_supported(version.string_value) {
		return false
	}
	if !has_capabilities || capabilities.kind != .Object {
		return false
	}
	if !has_server || server_info.kind != .Object {
		return false
	}
	name, has_name := lgcore.json_get(server_info, "name")
	server_version, has_ver := lgcore.json_get(server_info, "version")
	if !has_name || name.kind != .String || !has_ver || server_version.kind != .String {
		return false
	}
	return true
}

interpret_call_result :: proc(result: lgcore.Json_Value, allocator: mem.Allocator) -> Verdict {
	if _, has_structured := lgcore.json_get(result, "structuredContent"); has_structured {
		return Verdict{kind = .Unavailable}
	}
	if is_error, has_error := lgcore.json_get(result, "isError"); has_error {
		if is_error.kind == .Bool && is_error.bool_value {
			return Verdict{kind = .Unavailable}
		}
		if is_error.kind != .Bool && is_error.kind != .Null {
			return Verdict{kind = .Unavailable}
		}
	}
	content, has_content := lgcore.json_get(result, "content")
	if !has_content || content.kind != .Array || len(content.array) != 1 {
		return Verdict{kind = .Unavailable}
	}
	item := content.array[0]
	if item.kind != .Object {
		return Verdict{kind = .Unavailable}
	}
	item_type, has_type := lgcore.json_get(item, "type")
	text, has_text := lgcore.json_get(item, "text")
	if !has_type || item_type.kind != .String || item_type.string_value != "text" {
		return Verdict{kind = .Unavailable}
	}
	if !has_text || text.kind != .String {
		return Verdict{kind = .Unavailable}
	}
	if text.string_value == "{}" {
		return Verdict{kind = .Permit}
	}
	reason, ok := policy_denial(text.string_value, allocator)
	if !ok {
		return Verdict{kind = .Unavailable}
	}
	return Verdict{kind = .Deny, reason = reason}
}

consult_with :: proc(service_path: string, event: Event, allocator: mem.Allocator) -> Verdict {
	in_r, in_w, in_err := os.pipe()
	if in_err != nil {
		return Verdict{kind = .Unavailable}
	}
	out_r, out_w, out_err := os.pipe()
	if out_err != nil {
		os.close(in_r)
		os.close(in_w)
		return Verdict{kind = .Unavailable}
	}
	process, start_err := os.process_start(os.Process_Desc{
		command = []string{service_path},
		stdin   = in_r,
		stdout  = out_w,
		stderr  = nil,
	})
	// The parent keeps only the write end of the request pipe and the read end
	// of the reply pipe.
	os.close(in_r)
	os.close(out_w)
	if start_err != nil {
		os.close(in_w)
		os.close(out_r)
		return Verdict{kind = .Unavailable}
	}

	cleanup :: proc(process: os.Process, in_w, out_r: ^os.File) {
		os.close(in_w)
		os.close(out_r)
		_ = os.process_kill(process)
		_, _ = os.process_wait(process)
	}

	deadline := time.tick_add(time.tick_now(), CONSULT_TIMEOUT)
	write_fd := linux.Fd(os.fd(in_w))
	read_fd := linux.Fd(os.fd(out_r))
	verdict := Verdict{kind = .Unavailable}

	write_message :: proc(fd: linux.Fd, b: ^strings.Builder, deadline: time.Tick) -> bool {
		strings.write_byte(b, '\n')
		return write_all_deadline(fd, transmute([]byte)strings.to_string(b^), deadline)
	}

	// 1. initialize
	initialize := strings.builder_make(allocator)
	protocol.initialize_request(&initialize, 0, "latchguard-odin")
	if !write_message(write_fd, &initialize, deadline) {
		cleanup(process, in_w, out_r)
		return verdict
	}
	line, line_ok := read_line_deadline(read_fd, deadline, protocol.MAX_RESPONSE_LINE, allocator)
	if !line_ok {
		cleanup(process, in_w, out_r)
		return verdict
	}
	init_result, init_ok := parse_response(line, 0, allocator)
	if !init_ok || !validate_initialize(init_result) {
		cleanup(process, in_w, out_r)
		return verdict
	}

	// 2. notifications/initialized
	initialized := strings.builder_make(allocator)
	protocol.initialized_notification(&initialized)
	if !write_message(write_fd, &initialized, deadline) {
		cleanup(process, in_w, out_r)
		return verdict
	}

	// 3. tools/call authorize
	call := strings.builder_make(allocator)
	protocol.call_request(&call, 1, event.tool_name, event.has_command, event.command)
	if !write_message(write_fd, &call, deadline) {
		cleanup(process, in_w, out_r)
		return verdict
	}
	reply_line, reply_ok := read_line_deadline(read_fd, deadline, protocol.MAX_RESPONSE_LINE, allocator)
	if reply_ok {
		if result, parsed := parse_response(reply_line, 1, allocator); parsed {
			verdict = interpret_call_result(result, allocator)
		}
	}
	cleanup(process, in_w, out_r)
	return verdict
}

write_stream :: proc(file: ^os.File, data: []byte) -> bool {
	offset := 0
	for offset < len(data) {
		n, err := os.write(file, data[offset:])
		if n > 0 {
			offset += n
		}
		if err != nil || n <= 0 {
			return false
		}
	}
	return true
}

write_stream_string :: proc(file: ^os.File, text: string) -> bool {
	return write_stream(file, transmute([]byte)text)
}

write_stream_line :: proc(file: ^os.File, text: string) {
	_ = write_stream_string(file, text)
	_ = write_stream_string(file, "\n")
}

fail_unavailable :: proc() -> ! {
	write_stream_line(os.stderr, lgcore.UNAVAILABLE)
	os.exit(2)
}

main :: proc() {
	raw, raw_ok := read_event_bytes(context.temp_allocator)
	if !raw_ok || !lgcore.utf8_valid(raw) {
		fail_unavailable()
	}
	event, event_ok := parse_event(string(raw), context.temp_allocator)
	if !event_ok || event.hook_event_name != "PreToolUse" {
		fail_unavailable()
	}
	executable, exe_ok := lgcore.executable_path()
	if !exe_ok {
		fail_unavailable()
	}
	service_path := strings.concatenate({lgcore.path_dirname(executable), "/latchguard-mcp"}, context.temp_allocator)
	verdict := consult_with(service_path, event, context.temp_allocator)
	switch verdict.kind {
	case .Permit:
		write_stream_line(os.stdout, "{}")
		os.exit(0)
	case .Deny:
		write_stream_line(os.stderr, verdict.reason)
		os.exit(2)
	case .Unavailable:
		fail_unavailable()
	}
}
