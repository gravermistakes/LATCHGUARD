pub const POLICY_DENIAL: &str = "LATCHGUARD: outside authorized scope. Permitted: Bash with exact command 'printf LATCHGUARD_OK'.";

pub struct ToolRequest<'a> {
    pub tool_name: &'a str,
    pub command: Option<&'a str>,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Decision {
    Permit,
    Deny(&'static str),
}

pub fn authorize(request: ToolRequest<'_>) -> Decision {
    match (request.tool_name, request.command) {
        ("Bash", Some("printf LATCHGUARD_OK")) => Decision::Permit,
        _ => Decision::Deny(POLICY_DENIAL),
    }
}
