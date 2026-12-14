use latchguard_core::{authorize, Decision, ToolRequest};

#[test]
fn only_exact_request_passes() {
    let exact = "printf LATCHGUARD_OK";
    for (tool, command, permit) in [
        ("Bash", Some(exact), true),
        ("bash", Some(exact), false),
        ("Write", Some(exact), false),
        ("Read", None, false),
        ("mcp__other__exec", Some(exact), false),
        ("Bash", None, false),
        ("Bash", Some("pwd"), false),
        ("Bash", Some("printf LATCHGUARD_OK && pwd"), false),
        ("Bash", Some("printf LATCHGUARD_OK "), false),
        ("Bash", Some("printf latchguard_ok"), false),
        ("Bash", Some("printf LATCHGUARD_OK\n"), false),
    ] {
        let result = authorize(ToolRequest {
            tool_name: tool,
            command,
        });
        assert_eq!(result == Decision::Permit, permit, "{tool} {command:?}");
    }
}
