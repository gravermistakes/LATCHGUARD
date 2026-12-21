// Latchguard private MCP service, minimal Rust control (R2).
//
// Reads newline-delimited JSON-RPC requests, re-reads and fully re-validates
// <install root>/policy.json for every authorization decision, and answers over
// stdio. It never executes the proposed command and opens no network listener.

#![allow(dead_code)]

#[path = "core.rs"]
mod core;
#[path = "protocol.rs"]
mod protocol;

use std::io::{Read, Write};

use core::JsonValue;

const SERVER_NAME: &str = "latchguard-rust-min";

#[derive(Clone, Copy, PartialEq)]
enum State {
    New,
    Initialized,
    Ready,
}

enum LineStatus {
    Ok(Vec<u8>),
    Eof,
    Overflow,
    Error,
}

struct LineReader {
    pending: Vec<u8>,
    eof: bool,
}

impl LineReader {
    fn new() -> Self {
        LineReader {
            pending: Vec::new(),
            eof: false,
        }
    }

    // Reads one line without the newline, bounded by `limit` bytes. A clean
    // EOF at a line boundary is Eof; an unterminated final line is returned as
    // Ok. More than `limit` bytes before a newline is Overflow.
    fn read_line<R: Read>(&mut self, input: &mut R, limit: usize) -> LineStatus {
        loop {
            if let Some(index) = self.pending.iter().position(|&b| b == b'\n') {
                if index > limit {
                    return LineStatus::Overflow;
                }
                let line = self.pending[..index].to_vec();
                self.pending.drain(..index + 1);
                return LineStatus::Ok(line);
            }
            if self.pending.len() > limit {
                return LineStatus::Overflow;
            }
            if self.eof {
                if self.pending.is_empty() {
                    return LineStatus::Eof;
                }
                let line = std::mem::take(&mut self.pending);
                return LineStatus::Ok(line);
            }
            let mut chunk = [0u8; 8192];
            // Request at most the remaining allowance plus one probe byte so
            // an oversized line is never consumed in large chunks past limit.
            let want = (limit + 1 - self.pending.len()).min(chunk.len());
            match input.read(&mut chunk[..want]) {
                Ok(0) => {
                    self.eof = true;
                }
                Ok(n) => self.pending.extend_from_slice(&chunk[..n]),
                Err(ref error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(_) => return LineStatus::Error,
            }
        }
    }
}

fn write_stdout(bytes: &[u8]) -> bool {
    let stdout = std::io::stdout();
    let mut lock = stdout.lock();
    lock.write_all(bytes).is_ok() && lock.flush().is_ok()
}

fn send_line(message: &str) -> bool {
    let mut data = Vec::with_capacity(message.len() + 1);
    data.extend_from_slice(message.as_bytes());
    data.push(b'\n');
    write_stdout(&data)
}

fn handle_call(
    id: &JsonValue,
    params: Option<&JsonValue>,
    executable: Option<&str>,
) -> String {
    let params_object = match params {
        Some(value @ JsonValue::Object(_)) => Some(value),
        _ => None,
    };
    let name_ok = params_object
        .and_then(|p| p.get("name"))
        .and_then(JsonValue::as_str)
        .map(|name| name == "authorize")
        .unwrap_or(false);
    if !name_ok {
        return protocol::error_result(id, -32602, "tool not found");
    }
    let executable = match executable {
        Some(path) => path,
        None => return protocol::error_result(id, -32603, "authorization unavailable"),
    };
    let policy = match core::load_policy_for_exe(executable) {
        Some(policy) => policy,
        None => return protocol::error_result(id, -32603, "authorization unavailable"),
    };
    let arguments = params_object.and_then(|p| p.get("arguments"));
    let mut tool_name = "";
    let mut has_command = false;
    let mut command = "";
    if let Some(arguments @ JsonValue::Object(_)) = arguments {
        if let Some(name) = arguments.get("tool_name").and_then(JsonValue::as_str) {
            tool_name = name;
        }
        if let Some(text) = arguments.get("command").and_then(JsonValue::as_str) {
            has_command = true;
            command = text;
        }
    }
    if core::policy_permits(&policy, tool_name, has_command, command) {
        protocol::permit_result(id)
    } else {
        protocol::deny_result(id, &core::scope_message(&policy.allow))
    }
}

fn main() {
    let executable = core::executable_path();
    let exe_ok = executable.is_some();

    if std::env::args().skip(1).any(|arg| arg == "--scope") {
        let text = if exe_ok {
            match core::load_policy_for_exe(executable.as_deref().unwrap_or("")) {
                Some(policy) => core::notice(&policy.allow),
                None => core::UNAVAILABLE.to_string(),
            }
        } else {
            core::UNAVAILABLE.to_string()
        };
        let message = format!("{}\n", text);
        if write_stdout(message.as_bytes()) {
            std::process::exit(0);
        }
        std::process::exit(1);
    }

    let mut state = State::New;
    let mut reader = LineReader::new();
    let stdin = std::io::stdin();
    let mut input = stdin.lock();

    loop {
        let line = match reader.read_line(&mut input, protocol::MAX_RPC_LINE) {
            LineStatus::Ok(line) => line,
            LineStatus::Eof => return,
            LineStatus::Overflow | LineStatus::Error => std::process::exit(1),
        };
        let request = match core::json_parse(&line) {
            Some(request @ JsonValue::Object(_)) => request,
            _ => std::process::exit(1),
        };
        if request.get("jsonrpc").and_then(JsonValue::as_str) != Some("2.0") {
            std::process::exit(1);
        }
        let method = match request.get("method").and_then(JsonValue::as_str) {
            Some(method) => method.to_string(),
            None => std::process::exit(1),
        };
        let id = request.get("id");
        if id.is_none() {
            // Notification. Only notifications/initialized changes state.
            if state == State::Initialized && method == "notifications/initialized" {
                state = State::Ready;
            }
            continue;
        }
        let id_value = id.unwrap();
        if !matches!(id_value, JsonValue::Number { .. } | JsonValue::String(_)) {
            std::process::exit(1);
        }
        let params = request.get("params");
        let reply = match state {
            State::New => {
                if method != "initialize" {
                    std::process::exit(1);
                }
                let params_object = match params {
                    Some(value @ JsonValue::Object(_)) => value,
                    _ => std::process::exit(1),
                };
                let version = match params_object
                    .get("protocolVersion")
                    .and_then(JsonValue::as_str)
                {
                    Some(version) => version.to_string(),
                    None => std::process::exit(1),
                };
                if !matches!(params_object.get("capabilities"), Some(JsonValue::Object(_))) {
                    std::process::exit(1);
                }
                let client_info = match params_object.get("clientInfo") {
                    Some(value @ JsonValue::Object(_)) => value,
                    _ => std::process::exit(1),
                };
                if client_info.get("name").and_then(JsonValue::as_str).is_none()
                    || client_info
                        .get("version")
                        .and_then(JsonValue::as_str)
                        .is_none()
                {
                    std::process::exit(1);
                }
                state = State::Initialized;
                protocol::initialize_result(id_value, &version, SERVER_NAME)
            }
            State::Initialized => {
                // Requests are accepted only after notifications/initialized.
                std::process::exit(1);
            }
            State::Ready => match method.as_str() {
                "ping" => {
                    let mut reply = String::from("{\"jsonrpc\":\"2.0\",\"id\":");
                    core::write_json_value(&mut reply, id_value);
                    reply.push_str(",\"result\":{}}");
                    reply
                }
                "tools/list" => protocol::tools_list_result(id_value),
                "tools/call" => handle_call(id_value, params, executable.as_deref()),
                _ => protocol::error_result(id_value, -32601, "Method not found"),
            },
        };
        if !send_line(&reply) {
            std::process::exit(1);
        }
    }
}
