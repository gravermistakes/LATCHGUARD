//! Synchronous host adapter. A child MCP peer receives only the policy inputs.
use latchguard_core::POLICY_DENIAL;
use rmcp::{model::CallToolRequestParams, transport::TokioChildProcess, ServiceExt};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{error::Error, io, process::ExitCode, time::Duration};
use tokio::process::Command;

#[derive(Deserialize)]
struct Event {
    hook_event_name: String,
    tool_name: String,
    tool_input: serde_json::Map<String, Value>,
}

const UNAVAILABLE: &str = "LATCHGUARD: authorization unavailable or invalid. Permitted scope: Bash with exact command 'printf LATCHGUARD_OK'.";

async fn consult(event: Event) -> Result<bool, Box<dyn Error>> {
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
    let permit = match reply.content.as_slice() {
        [item] if reply.is_error != Some(true) && reply.structured_content.is_none() => {
            let text = &item.as_text().ok_or("expected text")?.text;
            if text == "{}" {
                true
            } else {
                let parsed: Value = serde_json::from_str(text)?;
                if parsed
                    != json!({"hookSpecificOutput": {"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason": POLICY_DENIAL}})
                {
                    return Err("unexpected verdict".into());
                }
                false
            }
        }
        _ => return Err("unexpected MCP response".into()),
    };
    client.cancel().await?;
    Ok(permit)
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> ExitCode {
    let event = serde_json::from_reader(io::stdin().lock());
    if let Ok(event) = event {
        match tokio::time::timeout(Duration::from_secs(8), consult(event)).await {
            Ok(Ok(true)) => {
                println!("{{}}");
                return ExitCode::SUCCESS;
            }
            Ok(Ok(false)) => {
                eprintln!("{POLICY_DENIAL}");
                return ExitCode::from(2);
            }
            _ => {}
        }
    }
    eprintln!("{UNAVAILABLE}");
    ExitCode::from(2)
}
