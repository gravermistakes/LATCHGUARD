//! End-to-end hook tests for operator-configured authorization.
//!
//! Each test builds a disposable plugin installation: both executables under
//! `target/debug/` and a `policy.json` at the installation root. The hook must read
//! that policy, never the current working directory.
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde_json::json;

const HOOK: &str = env!("CARGO_BIN_EXE_latchguard-hook");
const MCP: &str = env!("CARGO_BIN_EXE_latchguard-mcp");
const SCOPE_PREFIX: &str = "LATCHGUARD: outside authorized scope.";
const UNAVAILABLE: &str = "LATCHGUARD: authorization unavailable. The operator policy could not be read, parsed or validated. No command is authorized.";
const EXAMPLE: &str =
    r#"{"version":1,"allow":["pwd","git status","git status --short","printf LATCHGUARD_OK"]}"#;
/// Must match `MAX_EVENT_BYTES` in the hook.
const EVENT_LIMIT: usize = 1024 * 1024;
/// Must match `MAX_POLICY_BYTES` in the service.
const POLICY_LIMIT: usize = 64 * 1024;

struct Plugin {
    root: tempfile::TempDir,
    hook: PathBuf,
}

impl Plugin {
    fn new(policy: Option<&str>) -> Plugin {
        let root = tempfile::tempdir().unwrap();
        let bins = root.path().join("target/debug");
        fs::create_dir_all(&bins).unwrap();
        for (source, name) in [(HOOK, "latchguard-hook"), (MCP, "latchguard-mcp")] {
            let target = bins.join(name);
            fs::copy(source, &target).unwrap();
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                fs::set_permissions(&target, fs::Permissions::from_mode(0o755)).unwrap();
            }
        }
        if let Some(text) = policy {
            fs::write(root.path().join("policy.json"), text).unwrap();
        }
        Plugin {
            root,
            hook: bins.join("latchguard-hook"),
        }
    }

    fn path(&self) -> &Path {
        self.root.path()
    }

    fn set_policy(&self, text: &str) {
        fs::write(self.root.path().join("policy.json"), text).unwrap();
    }

    fn run(&self, event: &[u8]) -> (i32, String, String) {
        self.run_in(self.path(), event)
    }

    /// Runs the hook with an unrelated working directory, so a policy found by
    /// relative path would not count as the installation root.
    fn run_in(&self, cwd: &Path, event: &[u8]) -> (i32, String, String) {
        let mut child = Command::new(&self.hook)
            .current_dir(cwd)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        // An oversized event makes the hook exit before it reads every byte.
        if let Err(error) = child.stdin.take().unwrap().write_all(event) {
            assert_eq!(error.kind(), std::io::ErrorKind::BrokenPipe, "{error}");
        }
        let output = child.wait_with_output().unwrap();
        (
            output.status.code().unwrap_or(-1),
            String::from_utf8(output.stdout).unwrap(),
            String::from_utf8(output.stderr).unwrap(),
        )
    }
}

fn event(tool: &str, command: Option<&str>) -> Vec<u8> {
    let mut value = json!({
        "hook_event_name": "PreToolUse",
        "tool_name": tool,
        "tool_input": {},
    });
    if let Some(command) = command {
        value["tool_input"]["command"] = json!(command);
    }
    serde_json::to_vec(&value).unwrap()
}

fn assert_scope(stderr: &str) {
    assert!(stderr.starts_with(SCOPE_PREFIX), "stderr: {stderr}");
    assert!(stderr.contains("Permitted:"), "stderr: {stderr}");
}

fn assert_unavailable(stderr: &str) {
    assert!(stderr.trim_end() == UNAVAILABLE, "stderr: {stderr}");
    assert!(!stderr.contains("printf LATCHGUARD_OK"), "stderr: {stderr}");
}

#[test]
fn listed_command_is_permitted() {
    let plugin = Plugin::new(Some(EXAMPLE));
    let (code, stdout, stderr) = plugin.run(&event("Bash", Some("git status --short")));
    assert_eq!((code, stdout.as_str(), stderr.as_str()), (0, "{}\n", ""));
}

#[test]
fn unlisted_command_is_denied_with_scope() {
    let plugin = Plugin::new(Some(EXAMPLE));
    let (code, stdout, stderr) = plugin.run(&event("Bash", Some("printf OTHER")));
    assert_eq!(code, 2);
    assert_eq!(stdout, "");
    assert_scope(&stderr);
    assert!(stderr.contains("git status --short"), "stderr: {stderr}");
}

#[test]
fn composed_command_is_denied() {
    let plugin = Plugin::new(Some(EXAMPLE));
    for command in [
        "printf LATCHGUARD_OK && pwd",
        "pwd; id",
        "printf $(id)",
        "printf LATCHGUARD_OK > out",
        "sh -c pwd",
    ] {
        let (code, stdout, stderr) = plugin.run(&event("Bash", Some(command)));
        assert_eq!(code, 2, "{command}");
        assert_eq!(stdout, "", "{command}");
        assert_scope(&stderr);
    }
}

#[test]
fn policy_is_read_from_the_installation_not_the_working_directory() {
    let plugin = Plugin::new(Some(r#"{"version":1,"allow":["pwd"]}"#));
    let elsewhere = tempfile::tempdir().unwrap();
    fs::write(
        elsewhere.path().join("policy.json"),
        r#"{"version":1,"allow":["printf LATCHGUARD_OK"]}"#,
    )
    .unwrap();
    let (code, _, stderr) = plugin.run_in(
        elsewhere.path(),
        &event("Bash", Some("printf LATCHGUARD_OK")),
    );
    assert_eq!(code, 2, "the decoy policy must not be used");
    assert_scope(&stderr);
    let (code, stdout, _) = plugin.run_in(elsewhere.path(), &event("Bash", Some("pwd")));
    assert_eq!((code, stdout.as_str()), (0, "{}\n"));
}

#[test]
fn policy_is_reread_for_each_request() {
    let plugin = Plugin::new(Some(r#"{"version":1,"allow":["pwd"]}"#));
    assert_eq!(plugin.run(&event("Bash", Some("pwd"))).0, 0);
    plugin.set_policy(r#"{"version":1,"allow":[]}"#);
    let (code, _, stderr) = plugin.run(&event("Bash", Some("pwd")));
    assert_eq!(code, 2);
    assert_scope(&stderr);
}

#[test]
fn missing_policy_is_unavailable() {
    let plugin = Plugin::new(None);
    let (code, stdout, stderr) = plugin.run(&event("Bash", Some("pwd")));
    assert_eq!((code, stdout.as_str()), (2, ""));
    assert_unavailable(&stderr);
}

#[test]
fn bad_policies_are_unavailable() {
    for policy in [
        "",
        "{",
        "[]",
        r#"{"version":2,"allow":["pwd"]}"#,
        r#"{"version":1,"allow":"pwd"}"#,
        r#"{"version":1,"allow":["pwd"],"extra":1}"#,
        r#"{"version":1,"allow":["pwd","pwd"]}"#,
        r#"{"version":1,"allow":["pwd; id"]}"#,
        r#"{"version":1,"allow":["printf $(id)"]}"#,
        r#"{"version":1,"allow":["pwd "]} "#,
    ] {
        let plugin = Plugin::new(Some(policy));
        let (code, stdout, stderr) = plugin.run(&event("Bash", Some("pwd")));
        assert_eq!(code, 2, "policy: {policy}");
        assert_eq!(stdout, "", "policy: {policy}");
        assert_unavailable(&stderr);
    }
}

#[test]
fn unreadable_policy_is_unavailable() {
    let plugin = Plugin::new(Some(EXAMPLE));
    let path = plugin.path().join("policy.json");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&path, fs::Permissions::from_mode(0o000)).unwrap();
        if fs::read(&path).is_ok() {
            // Running as a user that ignores mode bits (for example root): skip.
            return;
        }
        let (code, _, stderr) = plugin.run(&event("Bash", Some("pwd")));
        assert_eq!(code, 2);
        assert_unavailable(&stderr);
    }
    #[cfg(not(unix))]
    let _ = path;
}

#[test]
fn invalid_utf8_in_unused_metadata_is_unavailable() {
    let plugin = Plugin::new(Some(EXAMPLE));
    let mut raw = b"{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"printf LATCHGUARD_OK\"},\"note\":\"".to_vec();
    raw.push(0xff);
    raw.extend_from_slice(b"\"}");
    let (code, stdout, stderr) = plugin.run(&raw);
    assert_eq!((code, stdout.as_str()), (2, ""));
    assert_unavailable(&stderr);
}

fn padded_event(total: usize) -> Vec<u8> {
    let mut raw = event("Bash", Some("printf LATCHGUARD_OK"));
    assert!(raw.len() <= total);
    raw.resize(total, b' ');
    raw
}

#[test]
fn event_over_the_limit_is_rejected_entirely() {
    let plugin = Plugin::new(Some(EXAMPLE));
    // The payload is one complete event plus padding. Truncating at the limit
    // would leave a parseable document, so the limit must reject the whole event.
    let (code, stdout, stderr) = plugin.run(&padded_event(EVENT_LIMIT + 1));
    assert_eq!((code, stdout.as_str()), (2, ""));
    assert_unavailable(&stderr);
}

#[test]
fn event_at_the_limit_is_accepted() {
    let plugin = Plugin::new(Some(EXAMPLE));
    let raw = padded_event(EVENT_LIMIT);
    let (code, stdout, stderr) = plugin.run(&raw);
    assert_eq!((code, stdout.as_str(), stderr.as_str()), (0, "{}\n", ""));
}

#[test]
fn policy_read_is_bounded() {
    let base = r#"{"version":1,"allow":["pwd"]}"#;
    let mut at_limit = base.to_string();
    at_limit.push_str(&" ".repeat(POLICY_LIMIT - at_limit.len()));
    let plugin = Plugin::new(Some(&at_limit));
    assert_eq!(plugin.run(&event("Bash", Some("pwd"))).0, 0);

    let mut over = base.to_string();
    over.push_str(&" ".repeat(POLICY_LIMIT + 1 - over.len()));
    let plugin = Plugin::new(Some(&over));
    let (code, _, stderr) = plugin.run(&event("Bash", Some("pwd")));
    assert_eq!(code, 2);
    assert_unavailable(&stderr);
}

#[test]
fn duplicate_policy_keys_are_unavailable() {
    let plugin = Plugin::new(Some(r#"{"version":1,"allow":["pwd"],"allow":["pwd"]}"#));
    let (code, _, stderr) = plugin.run(&event("Bash", Some("pwd")));
    assert_eq!(code, 2);
    assert_unavailable(&stderr);
}

#[cfg(unix)]
#[test]
fn unsupported_policy_file_types_are_unavailable() {
    let plugin = Plugin::new(None);
    let path = plugin.path().join("policy.json");
    fs::create_dir(&path).unwrap();
    let (code, _, stderr) = plugin.run(&event("Bash", Some("pwd")));
    assert_eq!(code, 2, "a directory must not be read as a policy");
    assert_unavailable(&stderr);
    fs::remove_dir(&path).unwrap();

    if Command::new("mkfifo")
        .arg(&path)
        .status()
        .map(|status| status.success())
        .unwrap_or(false)
    {
        let (code, _, stderr) = plugin.run(&event("Bash", Some("pwd")));
        assert_eq!(code, 2, "a FIFO must not be read as a policy");
        assert_unavailable(&stderr);
        fs::remove_file(&path).unwrap();
    }
}

fn scope_notice(plugin: &Plugin) -> (i32, String) {
    let service = plugin.path().join("target/debug/latchguard-mcp");
    let output = Command::new(&service).arg("--scope").output().unwrap();
    (
        output.status.code().unwrap_or(-1),
        String::from_utf8(output.stdout).unwrap(),
    )
}

#[test]
fn scope_notice_discloses_the_validated_allow_list() {
    let plugin = Plugin::new(Some(EXAMPLE));
    let (code, stdout) = scope_notice(&plugin);
    assert_eq!(code, 0);
    assert_eq!(
        stdout,
        "Latchguard restricts executable tool calls. Authorized: pwd, git status, \
git status --short, printf LATCHGUARD_OK. Ask the operator for expanded scope.\n"
    );
}

#[test]
fn scope_notice_reports_unavailable_without_a_valid_policy() {
    for policy in [
        None,
        Some("[1,[\"pwd\"]]"),
        Some(r#"{"version":1,"allow":["pwd"],"allow":["pwd"]}"#),
    ] {
        let plugin = Plugin::new(policy);
        let (code, stdout) = scope_notice(&plugin);
        assert_eq!(code, 0, "policy: {policy:?}");
        assert_eq!(stdout.trim_end(), UNAVAILABLE, "policy: {policy:?}");
        assert!(!stdout.contains("Authorized:"), "policy: {policy:?}");
    }
}

#[test]
fn tool_binding_is_enforced() {
    let plugin = Plugin::new(Some(EXAMPLE));
    for (tool, command) in [
        ("Read", None),
        ("Write", Some("pwd")),
        ("bash", Some("pwd")),
    ] {
        let (code, _, stderr) = plugin.run(&event(tool, command));
        assert_eq!(code, 2, "{tool}");
        assert_scope(&stderr);
    }
}
