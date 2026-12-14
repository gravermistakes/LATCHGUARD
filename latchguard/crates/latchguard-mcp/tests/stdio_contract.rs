use rmcp::{model::CallToolRequestParams, transport::TokioChildProcess, ServiceExt};
use serde_json::{json, Value};
use std::{
    io::Write,
    process::{Command, Stdio},
};

const SERVER: &str = env!("CARGO_BIN_EXE_latchguard-mcp");

#[tokio::test]
async fn stdio_authorization_contract() {
    let dir = tempfile::tempdir().unwrap();
    let mut command = tokio::process::Command::new(SERVER);
    command.current_dir(dir.path());
    let client = ().serve(TokioChildProcess::new(command).unwrap()).await.unwrap();
    let tools = client.list_all_tools().await.unwrap();
    assert_eq!(tools.len(), 1);
    assert_eq!(tools[0].name, "authorize");
    let exact = "printf LATCHGUARD_OK";
    for (arguments, permit) in [
        (json!({"tool_name":"Bash","command":exact}), true),
        (
            json!({"tool_name":"Bash","command":"touch forbidden"}),
            false,
        ),
        (json!({"tool_name":"Write","command":exact}), false),
        (json!({"tool_name":"Read"}), false),
        (json!({"tool_name":41,"command":exact}), false),
        (json!({"command":exact}), false),
        (json!({"tool_name":"Bash","command":[exact]}), false),
        (json!({"tool_name":"Bash","description":exact}), false),
    ] {
        let call = CallToolRequestParams::new("authorize")
            .with_arguments(arguments.as_object().unwrap().clone());
        let result = client.call_tool(call).await.unwrap();
        assert_ne!(result.is_error, Some(true));
        assert_eq!(result.content.len(), 1);
        let text = &result.content[0].as_text().unwrap().text;
        if permit {
            assert_eq!(text, "{}");
        } else {
            let body: Value = serde_json::from_str(text).unwrap();
            let hook = &body["hookSpecificOutput"];
            assert_eq!(hook["permissionDecision"], "deny");
            assert_eq!(hook["hookEventName"], "PreToolUse");
            assert!(hook["permissionDecisionReason"]
                .as_str()
                .unwrap()
                .contains(exact));
        }
    }
    assert!(client
        .call_tool(CallToolRequestParams::new("unknown"))
        .await
        .is_err());
    client.cancel().await.unwrap();
    assert_eq!(dir.path().read_dir().unwrap().count(), 0);
}

#[test]
fn malformed_frame_cannot_return_tool_success() {
    let mut child = Command::new(SERVER)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    child
        .stdin
        .take()
        .unwrap()
        .write_all(b"{bad-json\n")
        .unwrap();
    let output = child.wait_with_output().unwrap();
    for line in String::from_utf8(output.stdout).unwrap().lines() {
        let frame: Value = serde_json::from_str(line).unwrap();
        assert!(frame.get("result").is_none());
    }
}
