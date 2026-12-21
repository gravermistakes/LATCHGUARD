// MCP stdio wire helpers and reply validation for the minimal Rust control (R2).

use crate::core::{self, JsonValue};

pub const MAX_RPC_LINE: usize = 2 * 1024 * 1024;
pub const MAX_RESPONSE_LINE: usize = 256 * 1024;

const SUPPORTED_VERSIONS: [&str; 4] = [
    "2024-11-05",
    "2025-03-26",
    "2025-06-18",
    "2025-11-25",
];

pub fn version_supported(version: &str) -> bool {
    SUPPORTED_VERSIONS.contains(&version)
}

pub fn negotiate_version(version: &str) -> &str {
    if version_supported(version) {
        version
    } else {
        "2025-11-25"
    }
}

pub fn initialize_request(id: i64, client_name: &str) -> String {
    let mut out = format!(
        "{{\"jsonrpc\":\"2.0\",\"id\":{},\"method\":\"initialize\",\"params\":{{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{{}},\"clientInfo\":{{\"name\":",
        id
    );
    core::write_json_string(&mut out, client_name);
    out.push_str(",\"version\":\"0.2.0\"}}}");
    out
}

pub fn initialized_notification() -> String {
    "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}".to_string()
}

pub fn call_request(
    id: i64,
    tool_name: &str,
    has_command: bool,
    command: &JsonValue,
) -> String {
    let mut out = format!(
        "{{\"jsonrpc\":\"2.0\",\"id\":{},\"method\":\"tools/call\",\"params\":{{\"name\":\"authorize\",\"arguments\":{{\"tool_name\":",
        id
    );
    core::write_json_string(&mut out, tool_name);
    if has_command {
        out.push_str(",\"command\":");
        core::write_json_value(&mut out, command);
    }
    out.push_str("}}}");
    out
}

fn result_prefix(id: &JsonValue) -> String {
    let mut out = String::from("{\"jsonrpc\":\"2.0\",\"id\":");
    core::write_json_value(&mut out, id);
    out
}

pub fn initialize_result(id: &JsonValue, requested_version: &str, server_name: &str) -> String {
    let mut out = result_prefix(id);
    out.push_str(",\"result\":{\"protocolVersion\":");
    core::write_json_string(&mut out, negotiate_version(requested_version));
    out.push_str(",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":");
    core::write_json_string(&mut out, server_name);
    out.push_str(",\"version\":\"0.2.0\"}}}");
    out
}

pub fn tools_list_result(id: &JsonValue) -> String {
    let mut out = result_prefix(id);
    out.push_str(
        ",\"result\":{\"tools\":[{\"name\":\"authorize\",\"description\":\"Check a proposed tool request against the local operator policy.\",\"inputSchema\":{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"type\":\"object\",\"properties\":{\"tool_name\":{\"default\":null},\"command\":{\"default\":null}}}}]}}",
    );
    out
}

pub fn permit_result(id: &JsonValue) -> String {
    let mut out = result_prefix(id);
    out.push_str(",\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"{}\"}],\"isError\":false}}");
    out
}

pub fn deny_result(id: &JsonValue, reason: &str) -> String {
    let mut inner = String::from(
        "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":",
    );
    core::write_json_string(&mut inner, reason);
    inner.push_str("}}");

    let mut out = result_prefix(id);
    out.push_str(",\"result\":{\"content\":[{\"type\":\"text\",\"text\":");
    core::write_json_string(&mut out, &inner);
    out.push_str("}],\"isError\":false}}");
    out
}

pub fn error_result(id: &JsonValue, code: i64, message: &str) -> String {
    let mut out = result_prefix(id);
    out.push_str(",\"error\":{\"code\":");
    out.push_str(&code.to_string());
    out.push_str(",\"message\":");
    core::write_json_string(&mut out, message);
    out.push_str("}}");
    out
}

// ---------------------------------------------------------------------------
// Hook-side validation of service replies
// ---------------------------------------------------------------------------

#[derive(Clone, Debug)]
pub enum Verdict {
    Unavailable,
    Permit,
    Deny(String),
}

// Validates one JSON-RPC response frame and returns its result object.
pub fn parse_response(line: &[u8], expected_id: i64) -> Option<JsonValue> {
    let message = core::json_parse(line)?;
    if !matches!(message, JsonValue::Object(_)) {
        return None;
    }
    if message.get("jsonrpc").and_then(JsonValue::as_str) != Some("2.0") {
        return None;
    }
    if message.has("error") {
        return None;
    }
    match message.get("id")? {
        JsonValue::Number {
            int_value: Some(value),
            ..
        } if *value == expected_id => {}
        _ => return None,
    }
    let result = message.get("result")?;
    if !matches!(result, JsonValue::Object(_)) {
        return None;
    }
    Some(result.clone())
}

pub fn validate_initialize(result: &JsonValue) -> bool {
    let version = match result.get("protocolVersion").and_then(JsonValue::as_str) {
        Some(v) => v,
        None => return false,
    };
    if !version_supported(version) {
        return false;
    }
    if !matches!(result.get("capabilities"), Some(JsonValue::Object(_))) {
        return false;
    }
    let info = match result.get("serverInfo") {
        Some(value @ JsonValue::Object(_)) => value,
        _ => return false,
    };
    if info.get("name").and_then(JsonValue::as_str).is_none() {
        return false;
    }
    if info.get("version").and_then(JsonValue::as_str).is_none() {
        return false;
    }
    true
}

// Accepts exactly the documented denial object and returns its reason.
fn policy_denial(text: &str) -> Option<String> {
    let body = core::json_parse(text.as_bytes())?;
    let members = match &body {
        JsonValue::Object(members) => members,
        _ => return None,
    };
    if members.len() != 1 {
        return None;
    }
    let hook = body.get("hookSpecificOutput")?;
    let hook_members = match hook {
        JsonValue::Object(members) => members,
        _ => return None,
    };
    if hook_members.len() != 3 {
        return None;
    }
    if hook.get("hookEventName").and_then(JsonValue::as_str) != Some("PreToolUse") {
        return None;
    }
    if hook.get("permissionDecision").and_then(JsonValue::as_str) != Some("deny") {
        return None;
    }
    let reason = hook
        .get("permissionDecisionReason")
        .and_then(JsonValue::as_str)?;
    if !reason.starts_with(core::SCOPE_PREFIX) {
        return None;
    }
    Some(reason.to_string())
}

pub fn interpret_call_result(result: &JsonValue) -> Verdict {
    if result.has("structuredContent") {
        return Verdict::Unavailable;
    }
    if let Some(is_error) = result.get("isError") {
        match is_error {
            JsonValue::Bool(true) => return Verdict::Unavailable,
            JsonValue::Bool(false) | JsonValue::Null => {}
            _ => return Verdict::Unavailable,
        }
    }
    let content = match result.get("content") {
        Some(JsonValue::Array(items)) if items.len() == 1 => &items[0],
        _ => return Verdict::Unavailable,
    };
    if !matches!(content, JsonValue::Object(_)) {
        return Verdict::Unavailable;
    }
    if content.get("type").and_then(JsonValue::as_str) != Some("text") {
        return Verdict::Unavailable;
    }
    let text = match content.get("text").and_then(JsonValue::as_str) {
        Some(t) => t,
        None => return Verdict::Unavailable,
    };
    if text == "{}" {
        return Verdict::Permit;
    }
    match policy_denial(text) {
        Some(reason) => Verdict::Deny(reason),
        None => Verdict::Unavailable,
    }
}
