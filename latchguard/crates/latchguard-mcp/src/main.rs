use latchguard_core::{notice, Decision, Policy, ToolRequest, UNAVAILABLE};
use rmcp::{
    handler::server::wrapper::Parameters, schemars, tool, tool_handler, tool_router, ErrorData,
    ServerHandler, ServiceExt,
};
use serde::Deserialize;
use serde_json::{json, Value};
use std::io::Read;
use std::path::{Path, PathBuf};

/// Upper bound on the policy file that is read for one decision.
const MAX_POLICY_BYTES: u64 = 64 * 1024;

// Keep invalid field types representable so they receive the normal scope denial.
#[derive(Deserialize, schemars::JsonSchema)]
struct ProposedCall {
    #[serde(default)]
    tool_name: Value,
    #[serde(default)]
    command: Value,
}

/// Installation root of the plugin that owns this executable.
///
/// A Cargo release layout puts the service at `<root>/target/debug/<name>` or
/// `<root>/target/release/<name>`; any other layout treats the executable's own
/// directory as the root. The agent's working directory is never consulted.
fn install_root(executable: &Path) -> PathBuf {
    let Some(directory) = executable.parent() else {
        return PathBuf::from(".");
    };
    let name = directory.file_name().and_then(|name| name.to_str());
    let target = directory
        .parent()
        .and_then(Path::file_name)
        .and_then(|name| name.to_str())
        == Some("target");
    let root = match name {
        // <binary> or <root>/bin/<binary>: the plugin root is the parent.
        Some("bin") => directory.parent(),
        // Cargo layout: <root>/target/debug/<binary> or .../release/.
        Some("debug") | Some("release") if target => directory.parent().and_then(Path::parent),
        _ => None,
    };
    root.map(Path::to_path_buf)
        .unwrap_or_else(|| directory.to_path_buf())
}

/// Reads and fully validates `<install root>/policy.json` for one decision.
fn load_policy() -> Result<Policy, ErrorData> {
    let unavailable = || ErrorData::internal_error(UNAVAILABLE.to_owned(), None);
    let executable = std::env::current_exe().map_err(|_| unavailable())?;
    let path = install_root(&executable).join("policy.json");
    // Only a regular file is a policy. Directories, FIFOs and devices are rejected
    // before they are opened, so a special file can never block or stream forever.
    let metadata = std::fs::metadata(&path).map_err(|_| unavailable())?;
    if !metadata.is_file() {
        return Err(unavailable());
    }
    // The limit applies while reading. A file that grows after the metadata check
    // still cannot make the service allocate more than one byte past the limit.
    let mut bytes = Vec::new();
    std::fs::File::open(&path)
        .map_err(|_| unavailable())?
        .take(MAX_POLICY_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| unavailable())?;
    if bytes.len() as u64 > MAX_POLICY_BYTES {
        return Err(unavailable());
    }
    let text = std::str::from_utf8(&bytes).map_err(|_| unavailable())?;
    Policy::parse(text).map_err(|_| unavailable())
}

#[derive(Clone)]
struct Gate;

#[tool_router]
impl Gate {
    #[tool(description = "Check a proposed tool request against the local operator policy.")]
    fn authorize(&self, Parameters(call): Parameters<ProposedCall>) -> Result<String, ErrorData> {
        let policy = load_policy()?;
        match policy.authorize(ToolRequest {
            tool_name: call.tool_name.as_str().unwrap_or_default(),
            command: call.command.as_str(),
        }) {
            Decision::Permit => Ok("{}".to_owned()),
            Decision::Deny(reason) => Ok(json!({
                "hookSpecificOutput": {
                    "hookEventName": "PreToolUse",
                    "permissionDecision": "deny",
                    "permissionDecisionReason": reason
                }
            })
            .to_string()),
        }
    }
}

#[tool_handler]
impl ServerHandler for Gate {}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Session-start notice. The policy is loaded and validated by the same path
    // that decides PreToolUse requests; an invalid policy reports unavailability.
    if std::env::args()
        .skip(1)
        .any(|argument| argument == "--scope")
    {
        match load_policy() {
            Ok(policy) => println!("{}", notice(policy.allow())),
            Err(_) => println!("{UNAVAILABLE}"),
        }
        return Ok(());
    }
    Gate.serve(rmcp::transport::stdio())
        .await?
        .waiting()
        .await?;
    Ok(())
}
