use latchguard_core::{authorize, Decision, ToolRequest};
use rmcp::{
    handler::server::wrapper::Parameters, schemars, tool, tool_handler, tool_router, ServerHandler,
    ServiceExt,
};
use serde::Deserialize;
use serde_json::{json, Value};

// Keep invalid field types representable so they receive the normal scope denial.
#[derive(Deserialize, schemars::JsonSchema)]
struct ProposedCall {
    #[serde(default)]
    tool_name: Value,
    #[serde(default)]
    command: Value,
}

#[derive(Clone)]
struct Gate;

#[tool_router]
impl Gate {
    #[tool(description = "Check a proposed tool request against the local demonstration policy.")]
    fn authorize(&self, Parameters(call): Parameters<ProposedCall>) -> String {
        match authorize(ToolRequest {
            tool_name: call.tool_name.as_str().unwrap_or_default(),
            command: call.command.as_str(),
        }) {
            Decision::Permit => "{}".to_owned(),
            Decision::Deny(reason) => json!({
                "hookSpecificOutput": {
                    "hookEventName": "PreToolUse",
                    "permissionDecision": "deny",
                    "permissionDecisionReason": reason
                }
            })
            .to_string(),
        }
    }
}

#[tool_handler]
impl ServerHandler for Gate {}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    Gate.serve(rmcp::transport::stdio())
        .await?
        .waiting()
        .await?;
    Ok(())
}
