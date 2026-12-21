// MCP stdio wire helpers shared by the Odin hook and service.
//
// Messages are newline-delimited JSON-RPC 2.0. The shapes match the pinned
// Rust and SWI-Prolog peers: initialize, notifications/initialized, tools/list
// exposing `authorize`, and tools/call with permit `{}` or the documented
// denial object.
package protocol

import "core:fmt"
import "core:strings"
import lgcore "../core"

MAX_RPC_LINE :: 2 * 1024 * 1024 // service request bound, documented in the contract
MAX_RESPONSE_LINE :: 256 * 1024 // hook response bound

SUPPORTED_VERSIONS :: [?]string {
	"2024-11-05",
	"2025-03-26",
	"2025-06-18",
	"2025-11-25",
}

version_supported :: proc(version: string) -> bool {
	for supported in SUPPORTED_VERSIONS {
		if supported == version {
			return true
		}
	}
	return false
}

negotiate_version :: proc(version: string) -> string {
	if version_supported(version) {
		return version
	}
	return "2025-11-25"
}

write_id :: proc(b: ^strings.Builder, id: lgcore.Json_Value) {
	lgcore.write_json_value(b, id)
}

initialize_request :: proc(b: ^strings.Builder, id: i64, client_name: string) {
	strings.write_string(b, `{"jsonrpc":"2.0","id":`)
	fmt.sbprintf(b, "%d", id)
	strings.write_string(b, `,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":`)
	lgcore.write_json_string(b, client_name)
	strings.write_string(b, `,"version":"0.2.0"}}}`)
}

initialized_notification :: proc(b: ^strings.Builder) {
	strings.write_string(b, `{"jsonrpc":"2.0","method":"notifications/initialized"}`)
}

call_request :: proc(
	b: ^strings.Builder,
	id: i64,
	tool_name: string,
	has_command: bool,
	command: lgcore.Json_Value,
) {
	strings.write_string(b, `{"jsonrpc":"2.0","id":`)
	fmt.sbprintf(b, "%d", id)
	strings.write_string(b, `,"method":"tools/call","params":{"name":"authorize","arguments":{"tool_name":`)
	lgcore.write_json_string(b, tool_name)
	if has_command {
		strings.write_string(b, `,"command":`)
		lgcore.write_json_value(b, command)
	}
	strings.write_string(b, `}}}`)
}

initialize_result :: proc(b: ^strings.Builder, id: lgcore.Json_Value, requested_version: string, server_name: string) {
	strings.write_string(b, `{"jsonrpc":"2.0","id":`)
	write_id(b, id)
	strings.write_string(b, `,"result":{"protocolVersion":`)
	lgcore.write_json_string(b, negotiate_version(requested_version))
	strings.write_string(b, `,"capabilities":{"tools":{}},"serverInfo":{"name":`)
	lgcore.write_json_string(b, server_name)
	strings.write_string(b, `,"version":"0.2.0"}}}`)
}

tools_list_result :: proc(b: ^strings.Builder, id: lgcore.Json_Value) {
	strings.write_string(b, `{"jsonrpc":"2.0","id":`)
	write_id(b, id)
	strings.write_string(
		b,
		`,"result":{"tools":[{"name":"authorize","description":"Check a proposed tool request against the local operator policy.","inputSchema":{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","properties":{"tool_name":{"default":null},"command":{"default":null}}}}]}}`,
	)
}

permit_result :: proc(b: ^strings.Builder, id: lgcore.Json_Value) {
	strings.write_string(b, `{"jsonrpc":"2.0","id":`)
	write_id(b, id)
	strings.write_string(b, `,"result":{"content":[{"type":"text","text":"{}"}],"isError":false}}`)
}

deny_result :: proc(b: ^strings.Builder, id: lgcore.Json_Value, reason: string) {
	strings.write_string(b, `{"jsonrpc":"2.0","id":`)
	write_id(b, id)
	strings.write_string(b, `,"result":{"content":[{"type":"text","text":`)
	// text is the JSON document of the denial object, encoded as a JSON string.
	inner := strings.builder_make(context.temp_allocator)
	strings.write_string(&inner, `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":`)
	lgcore.write_json_string(&inner, reason)
	strings.write_string(&inner, `}}`)
	lgcore.write_json_string(b, strings.to_string(inner))
	strings.write_string(b, `}],"isError":false}}`)
}

error_result :: proc(b: ^strings.Builder, id: lgcore.Json_Value, code: int, message: string) {
	strings.write_string(b, `{"jsonrpc":"2.0","id":`)
	write_id(b, id)
	strings.write_string(b, `,"error":{"code":`)
	fmt.sbprintf(b, "%d", code)
	strings.write_string(b, `,"message":`)
	lgcore.write_json_string(b, message)
	strings.write_string(b, `}}`)
}
