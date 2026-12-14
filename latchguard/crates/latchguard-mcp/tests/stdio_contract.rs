use rmcp::{model::CallToolRequestParams, transport::TokioChildProcess, ServiceExt};
use serde_json::{json, Value};
use std::fs;
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};

const SERVER: &str = env!("CARGO_BIN_EXE_latchguard-mcp");
const HOOK: &str = env!("CARGO_BIN_EXE_latchguard-hook");
const SCOPE_PREFIX: &str = "LATCHGUARD: outside authorized scope.";
const EXAMPLE: &str =
    r#"{"version":1,"allow":["pwd","git status","git status --short","printf LATCHGUARD_OK"]}"#;

/// Installs both executables under `target/debug/` with a policy at the root.
fn plugin(policy: Option<&str>) -> (tempfile::TempDir, PathBuf) {
    let root = tempfile::tempdir().unwrap();
    let bins = root.path().join("target/debug");
    fs::create_dir_all(&bins).unwrap();
    for (source, name) in [(HOOK, "latchguard-hook"), (SERVER, "latchguard-mcp")] {
        // Copy then rename, so a parallel exec never sees a half-written file.
        let staging = bins.join(format!("{name}.staging"));
        fs::copy(source, &staging).unwrap();
        fs::rename(&staging, bins.join(name)).unwrap();
        let target = bins.join(name);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&target, fs::Permissions::from_mode(0o755)).unwrap();
        }
    }
    if let Some(text) = policy {
        fs::write(root.path().join("policy.json"), text).unwrap();
    }
    (root, bins.join("latchguard-mcp"))
}

async fn call(binary: &PathBuf, arguments: Value) -> Result<Value, String> {
    let mut command = tokio::process::Command::new(binary);
    command.current_dir(binary.parent().unwrap());
    let client = ().serve(TokioChildProcess::new(command).unwrap()).await.unwrap();
    let call = CallToolRequestParams::new("authorize")
        .with_arguments(arguments.as_object().unwrap().clone());
    let reply = client
        .call_tool(call)
        .await
        .map_err(|error| format!("{error:?}"))?;
    assert_ne!(reply.is_error, Some(true));
    assert_eq!(reply.content.len(), 1);
    let text = &reply.content[0].as_text().unwrap().text;
    client.cancel().await.unwrap();
    Ok(json!(text))
}

#[tokio::test]
async fn stdio_authorization_contract() {
    let (_root, server) = plugin(Some(EXAMPLE));
    let exact = "printf LATCHGUARD_OK";
    for (arguments, permit) in [
        (json!({"tool_name":"Bash","command":"pwd"}), true),
        (json!({"tool_name":"Bash","command":exact}), true),
        (json!({"tool_name":"Bash","command":"printf OTHER"}), false),
        (
            json!({"tool_name":"Bash","command":"touch forbidden"}),
            false,
        ),
        (
            json!({"tool_name":"Bash","command":format!("{exact} && pwd")}),
            false,
        ),
        (json!({"tool_name":"Write","command":"pwd"}), false),
        (json!({"tool_name":"Read"}), false),
        (json!({"tool_name":41,"command":"pwd"}), false),
        (json!({"command":"pwd"}), false),
        (json!({"tool_name":"Bash","command":["pwd"]}), false),
        (json!({"tool_name":"Bash","description":"pwd"}), false),
    ] {
        let text = call(&server, arguments).await.unwrap();
        let text = text.as_str().unwrap().to_owned();
        if permit {
            assert_eq!(text, "{}");
        } else {
            let body: Value = serde_json::from_str(&text).unwrap();
            let hook = &body["hookSpecificOutput"];
            assert_eq!(hook["permissionDecision"], "deny");
            assert_eq!(hook["hookEventName"], "PreToolUse");
            let reason = hook["permissionDecisionReason"].as_str().unwrap();
            assert!(reason.starts_with(SCOPE_PREFIX), "{reason}");
        }
    }
    let client =
        ().serve(TokioChildProcess::new(tokio::process::Command::new(&server)).unwrap())
            .await
            .unwrap();
    assert!(client
        .call_tool(CallToolRequestParams::new("unknown"))
        .await
        .is_err());
    client.cancel().await.unwrap();
}

#[tokio::test]
async fn invalid_policy_makes_the_service_fail_closed() {
    for policy in [
        None,
        Some(""),
        Some("{"),
        Some(r#"{"version":2,"allow":["pwd"]}"#),
    ] {
        let (_root, server) = plugin(policy);
        let result = call(&server, json!({"tool_name":"Bash","command":"pwd"})).await;
        assert!(result.is_err(), "policy {policy:?} must fail closed");
    }
}

#[tokio::test]
async fn policy_is_reloaded_for_every_call() {
    let (root, server) = plugin(Some(r#"{"version":1,"allow":["pwd"]}"#));
    assert_eq!(
        call(&server, json!({"tool_name":"Bash","command":"pwd"}))
            .await
            .unwrap(),
        json!("{}")
    );
    fs::write(
        root.path().join("policy.json"),
        r#"{"version":1,"allow":[]}"#,
    )
    .unwrap();
    let text = call(&server, json!({"tool_name":"Bash","command":"pwd"}))
        .await
        .unwrap();
    assert!(text
        .as_str()
        .unwrap()
        .starts_with(r#"{"hookSpecificOutput""#));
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
