//! Synchronous host adapter. A child MCP peer receives only the policy inputs.
use latchguard_core::{SCOPE_PREFIX, UNAVAILABLE};
use rmcp::{model::CallToolRequestParams, transport::TokioChildProcess, ServiceExt};
use serde::Deserialize;
use serde_json::Value;
use std::io::Read;
use std::{error::Error, io, process::ExitCode, time::Duration};
use tokio::process::Command;

/// Upper bound on one hook event read from standard input.
const MAX_EVENT_BYTES: u64 = 1024 * 1024;

#[derive(Deserialize)]
struct Event {
    hook_event_name: String,
    tool_name: String,
    tool_input: serde_json::Map<String, Value>,
}

enum Verdict {
    Permit,
    Deny(String),
}

/// Reads the whole event, validates UTF-8, then parses JSON.
///
/// `serde_json` skips unknown fields without validating their string content, so the
/// decode happens before parsing to reject any malformed byte anywhere in the event.
/// One byte over the limit rejects the whole event: a truncated prefix is never parsed.
fn read_event() -> Result<Event, Box<dyn Error>> {
    let mut raw = Vec::new();
    io::stdin()
        .lock()
        .take(MAX_EVENT_BYTES + 1)
        .read_to_end(&mut raw)?;
    if raw.len() as u64 > MAX_EVENT_BYTES {
        return Err("event exceeds the size limit".into());
    }
    let text = std::str::from_utf8(&raw)?;
    Ok(serde_json::from_str(text)?)
}

/// Accepts exactly the documented denial object and returns its reason.
fn policy_denial(text: &str) -> Result<String, Box<dyn Error>> {
    let parsed: Value = serde_json::from_str(text)?;
    let Some(hook) = parsed.get("hookSpecificOutput").and_then(Value::as_object) else {
        return Err("unexpected verdict".into());
    };
    if parsed.as_object().map(|object| object.len()) != Some(1) || hook.len() != 3 {
        return Err("unexpected verdict".into());
    }
    let reason = hook
        .get("permissionDecisionReason")
        .and_then(Value::as_str)
        .ok_or("unexpected verdict")?;
    if hook.get("hookEventName").and_then(Value::as_str) != Some("PreToolUse")
        || hook.get("permissionDecision").and_then(Value::as_str) != Some("deny")
        || !reason.starts_with(SCOPE_PREFIX)
    {
        return Err("unexpected verdict".into());
    }
    Ok(reason.to_owned())
}

async fn consult(event: Event) -> Result<Verdict, Box<dyn Error>> {
    if event.hook_event_name != "PreToolUse" {
        return Err("unexpected hook event".into());
    }
    let server = std::env::current_exe()?.with_file_name("latchguard-mcp");
    // Ensure a timed-out authorization request cannot leave a private MCP child
    // running after this short-lived hook exits. Tokio defaults to no kill-on-drop.
    let mut command = Command::new(server);
    command.kill_on_drop(true);
    let client = ().serve(TokioChildProcess::new(command)?).await?;
    let mut arguments = serde_json::Map::new();
    arguments.insert("tool_name".into(), Value::String(event.tool_name));
    if let Some(command) = event.tool_input.get("command") {
        arguments.insert("command".into(), command.clone());
    }
    let reply = client
        .call_tool(CallToolRequestParams::new("authorize").with_arguments(arguments))
        .await?;
    let verdict = match reply.content.as_slice() {
        [item] if reply.is_error != Some(true) && reply.structured_content.is_none() => {
            let text = &item.as_text().ok_or("expected text")?.text;
            if text == "{}" {
                Verdict::Permit
            } else {
                Verdict::Deny(policy_denial(text)?)
            }
        }
        _ => return Err("unexpected MCP response".into()),
    };
    client.cancel().await?;
    Ok(verdict)
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> ExitCode {
    if let Ok(event) = read_event() {
        match tokio::time::timeout(Duration::from_secs(8), consult(event)).await {
            Ok(Ok(Verdict::Permit)) => {
                println!("{{}}");
                return ExitCode::SUCCESS;
            }
            Ok(Ok(Verdict::Deny(reason))) => {
                eprintln!("{reason}");
                return ExitCode::from(2);
            }
            _ => {}
        }
    }
    eprintln!("{UNAVAILABLE}");
    ExitCode::from(2)
}
