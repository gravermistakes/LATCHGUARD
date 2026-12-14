//! Operator-configured authorization for the Latchguard v0.2 demonstrator.
//!
//! The policy is a JSON document with the shape
//! `{"version": 1, "allow": ["<exact command>", ...]}`. Every decision re-reads and
//! re-validates the whole policy. An entry that is not one of the supported literal
//! command forms makes the whole policy invalid, so no partial grant can occur.
//! A repeated key is rejected: an ambiguous document never authorizes.
use serde::Deserialize;
use std::fmt;

/// Fixed prefix of every scope denial. The host adapter checks it before reporting a denial.
pub const SCOPE_PREFIX: &str = "LATCHGUARD: outside authorized scope.";
/// Message used when the policy is missing, unreadable, malformed or unsupported.
pub const UNAVAILABLE: &str = "LATCHGUARD: authorization unavailable. The operator policy could not be read, parsed or validated. No command is authorized.";
/// The only supported policy version.
pub const POLICY_VERSION: u64 = 1;
/// Maximum number of allow entries.
pub const MAX_ENTRIES: usize = 64;
/// Maximum length of one allow entry, in bytes.
pub const MAX_ENTRY_LEN: usize = 128;
/// Fixed start of the session-start scope notice.
pub const NOTICE_HEAD: &str = "Latchguard restricts executable tool calls. Authorized:";
/// Fixed end of the session-start scope notice.
pub const NOTICE_TAIL: &str = " Ask the operator for expanded scope.";
/// Maximum number of entries quoted in a denial message.
pub const MAX_QUOTED_ENTRIES: usize = 8;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ToolRequest<'a> {
    pub tool_name: &'a str,
    pub command: Option<&'a str>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Decision {
    Permit,
    Deny(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicyError {
    /// The document is not valid JSON or not a JSON object.
    Malformed,
    /// The shape, version or an entry is not supported.
    Unsupported,
    /// A size limit was exceeded.
    Bounded,
}

impl fmt::Display for PolicyError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let reason = match self {
            PolicyError::Malformed => "policy is not valid JSON",
            PolicyError::Unsupported => "policy shape or entry is not supported",
            PolicyError::Bounded => "policy exceeds a size limit",
        };
        formatter.write_str(reason)
    }
}

/// Strict wire shape. `serde` reports a repeated or unknown key as a data error,
/// so a document with two `allow` keys never reaches the entry checks.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawPolicy {
    version: u64,
    allow: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct Policy {
    allow: Vec<String>,
}

impl Policy {
    /// Parses and fully validates a policy document.
    pub fn parse(text: &str) -> Result<Policy, PolicyError> {
        // A policy is a JSON object. Serde also accepts a positional sequence for a
        // struct, so the document type is checked before the strict shape below.
        let value: serde_json::Value =
            serde_json::from_str(text).map_err(|_| PolicyError::Malformed)?;
        if !value.is_object() {
            return Err(PolicyError::Malformed);
        }
        // Duplicate keys, unknown keys, missing keys and wrong value types are all
        // data errors; only broken JSON is malformed. Both outcomes deny.
        let raw: RawPolicy = serde_json::from_str(text).map_err(|error| {
            if error.classify() == serde_json::error::Category::Data {
                PolicyError::Unsupported
            } else {
                PolicyError::Malformed
            }
        })?;
        if raw.version != POLICY_VERSION {
            return Err(PolicyError::Unsupported);
        }
        if raw.allow.len() > MAX_ENTRIES {
            return Err(PolicyError::Bounded);
        }
        let mut allow: Vec<String> = Vec::with_capacity(raw.allow.len());
        for command in raw.allow {
            if command.len() > MAX_ENTRY_LEN {
                return Err(PolicyError::Bounded);
            }
            if !is_supported_command(&command) || allow.iter().any(|seen| seen == &command) {
                return Err(PolicyError::Unsupported);
            }
            allow.push(command);
        }
        Ok(Policy { allow })
    }

    pub fn allow(&self) -> &[String] {
        &self.allow
    }

    /// Compares the decoded tool name and command literally. No shell parsing, no execution.
    pub fn authorize(&self, request: ToolRequest<'_>) -> Decision {
        match (request.tool_name, request.command) {
            ("Bash", Some(command)) if self.allow.iter().any(|entry| entry == command) => {
                Decision::Permit
            }
            _ => Decision::Deny(scope_message(&self.allow)),
        }
    }
}

/// True when the string is one of the four supported literal command forms.
pub fn is_supported_command(command: &str) -> bool {
    match command {
        "pwd" | "git status" | "git status --short" => true,
        _ => match command.strip_prefix("printf ") {
            Some(token) => {
                !token.is_empty()
                    && token
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
            }
            None => false,
        },
    }
}

/// Session-start notice. It lists the commands of a policy that already passed
/// validation, so it can never advertise a command the gate would not permit.
pub fn notice(allow: &[String]) -> String {
    if allow.is_empty() {
        format!("{NOTICE_HEAD} none.{NOTICE_TAIL}")
    } else {
        format!("{NOTICE_HEAD} {}.{NOTICE_TAIL}", allow.join(", "))
    }
}

/// Human-readable denial that reports the configured scope.
pub fn scope_message(allow: &[String]) -> String {
    if allow.is_empty() {
        return format!("{SCOPE_PREFIX} Permitted: none.");
    }
    let shown: Vec<&str> = allow
        .iter()
        .take(MAX_QUOTED_ENTRIES)
        .map(String::as_str)
        .collect();
    let mut message = format!("{SCOPE_PREFIX} Permitted: {}", shown.join(", "));
    if allow.len() > shown.len() {
        message.push_str(&format!(" (+{} more)", allow.len() - shown.len()));
    }
    message.push('.');
    message
}
