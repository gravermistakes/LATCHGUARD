use latchguard_core::{
    is_supported_command, notice, Decision, Policy, ToolRequest, SCOPE_PREFIX, UNAVAILABLE,
};

const EXAMPLE: &str =
    r#"{"version":1,"allow":["pwd","git status","git status --short","printf LATCHGUARD_OK"]}"#;

fn policy(json: &str) -> Policy {
    Policy::parse(json).expect("policy should be valid")
}

fn decision(policy: &Policy, tool: &str, command: Option<&str>) -> Decision {
    policy.authorize(ToolRequest {
        tool_name: tool,
        command,
    })
}

#[test]
fn only_policy_entries_are_permitted() {
    let policy = policy(EXAMPLE);
    for (tool, command, permit) in [
        ("Bash", Some("pwd"), true),
        ("Bash", Some("git status"), true),
        ("Bash", Some("git status --short"), true),
        ("Bash", Some("printf LATCHGUARD_OK"), true),
        // Not in this policy, although the form is supported.
        ("Bash", Some("printf OTHER"), false),
        ("Bash", Some("git status --porcelain"), false),
        // Case, whitespace and exact bytes matter.
        ("bash", Some("pwd"), false),
        ("Bash", Some("PWD"), false),
        ("Bash", Some("pwd "), false),
        ("Bash", Some(" pwd"), false),
        ("Bash", Some("pwd\n"), false),
        ("Bash", Some("git  status"), false),
        ("Bash", Some("git status --short "), false),
        // Shell composition is never a match.
        ("Bash", Some("pwd; id"), false),
        ("Bash", Some("pwd && id"), false),
        ("Bash", Some("pwd | id"), false),
        ("Bash", Some("printf LATCHGUARD_OK && pwd"), false),
        ("Bash", Some("$(pwd)"), false),
        // Tool binding.
        ("Read", None, false),
        ("Write", Some("pwd"), false),
        ("mcp__other__exec", Some("pwd"), false),
        ("Bash", None, false),
    ] {
        let result = decision(&policy, tool, command);
        assert_eq!(result == Decision::Permit, permit, "{tool} {command:?}");
        match result {
            Decision::Permit => {}
            Decision::Deny(reason) => assert!(reason.starts_with(SCOPE_PREFIX), "{reason}"),
        }
    }
}

#[test]
fn empty_allow_list_denies_everything() {
    let policy = policy(r#"{"version":1,"allow":[]}"#);
    assert_eq!(
        decision(&policy, "Bash", Some("pwd")),
        Decision::Deny(format!("{SCOPE_PREFIX} Permitted: none."))
    );
}

#[test]
fn supported_forms_are_exact_literals() {
    for command in [
        "pwd",
        "git status",
        "git status --short",
        "printf A",
        "printf _",
        "printf a0_Z9",
    ] {
        assert!(
            is_supported_command(command),
            "{command:?} should be supported"
        );
    }
    for command in [
        "",
        " ",
        "pwd ",
        " pwd",
        "pwd;",
        "pwd; id",
        "pwd && id",
        "pwd || id",
        "pwd | id",
        "pwd > out",
        "pwd < in",
        "pwd >> out",
        "pwd &",
        "printf",
        "printf ",
        "printf  A",
        "printf A B",
        "printf A B C",
        "printf %s",
        "printf 'A'",
        "printf \"A\"",
        "printf $(id)",
        "printf `id`",
        "printf ${HOME}",
        "printf A>out",
        "printf -v X A",
        "echo A",
        "sh -c pwd",
        "bash -c pwd",
        "/bin/sh -c pwd",
        "eval pwd",
        "exec pwd",
        "X=1 pwd",
        "X=1",
        "env pwd",
        "command pwd",
        "git status --short --ignored",
        "git  status",
        "GIT status",
        "git\tstatus",
        "(pwd)",
        "{ pwd; }",
        "pwd\npwd",
    ] {
        assert!(
            !is_supported_command(command),
            "{command:?} should be unsupported"
        );
    }
}

#[test]
fn policy_validation_rejects_anything_unsupported() {
    let invalid = [
        "",
        " ",
        "{",
        "[]",
        "null",
        "\"pwd\"",
        "{}",
        r#"{"version":1}"#,
        r#"{"allow":["pwd"]}"#,
        r#"{"version":2,"allow":["pwd"]}"#,
        r#"{"version":0,"allow":["pwd"]}"#,
        r#"{"version":1.0,"allow":["pwd"]}"#,
        r#"{"version":"1","allow":["pwd"]}"#,
        r#"{"version":null,"allow":["pwd"]}"#,
        r#"{"version":1,"allow":"pwd"}"#,
        r#"{"version":1,"allow":{}}"#,
        r#"{"version":1,"allow":[1]}"#,
        r#"{"version":1,"allow":["pwd",null]}"#,
        r#"{"version":1,"allow":["pwd"],"extra":true}"#,
        r#"{"version":1,"allow":["pwd","pwd"]}"#,
        r#"{"version":1,"allow":[""]}"#,
        r#"{"version":1,"allow":["pwd; id"]}"#,
        r#"{"version":1,"allow":["pwd && id"]}"#,
        r#"{"version":1,"allow":["$(pwd)"]}"#,
        r#"{"version":1,"allow":["printf $(id)"]}"#,
        r#"{"version":1,"allow":["printf %s"]}"#,
        r#"{"version":1,"allow":["bash -c pwd"]}"#,
        r#"{"version":1,"allow":["X=1 pwd"]}"#,
        r#"{"version":1,"allow":["pwd "]} "#,
        r#"{"version":1,"allow":[" pwd"]}"#,
    ];
    for json in invalid {
        assert!(Policy::parse(json).is_err(), "should be rejected: {json}");
    }
}

#[test]
fn duplicate_object_keys_are_rejected() {
    for json in [
        r#"{"version":1,"allow":["pwd"],"allow":["pwd"]}"#,
        r#"{"version":1,"version":1,"allow":["pwd"]}"#,
        r#"{"allow":["pwd"],"allow":["pwd"],"version":1}"#,
        r#"{"version":1,"allow":["pwd"],"allow":["pwd; id"]}"#,
    ] {
        assert!(
            Policy::parse(json).is_err(),
            "duplicate keys must never authorize: {json}"
        );
    }
}

#[test]
fn sequence_representation_is_not_a_policy() {
    // A Serde struct can be written as a sequence by some encoders. A positional
    // array is never a policy, even when its values would be valid in an object.
    for json in [
        r#"[1,["pwd"]]"#,
        r#"[1,["printf LATCHGUARD_OK"]]"#,
        r#"[1,[]]"#,
        r#"[1,["pwd"],"extra"]"#,
    ] {
        assert!(
            Policy::parse(json).is_err(),
            "a JSON array must never authorize: {json}"
        );
    }
}

#[test]
fn notice_lists_the_validated_allow_list() {
    let example = policy(EXAMPLE);
    assert_eq!(
        notice(example.allow()),
        "Latchguard restricts executable tool calls. Authorized: pwd, git status, \
git status --short, printf LATCHGUARD_OK. Ask the operator for expanded scope."
    );
    let empty = policy(r#"{"version":1,"allow":[]}"#);
    assert_eq!(
        notice(empty.allow()),
        "Latchguard restricts executable tool calls. Authorized: none. \
Ask the operator for expanded scope."
    );
}

#[test]
fn policy_validation_accepts_documented_shape() {
    for json in [
        r#"{"version":1,"allow":[]}"#,
        r#"{"version":1,"allow":["pwd"]}"#,
        r#"{"version":1,"allow":["printf A_b9"]}"#,
        r#" {"version":1, "allow": ["git status"]} "#,
        EXAMPLE,
    ] {
        assert!(Policy::parse(json).is_ok(), "should be accepted: {json}");
    }
}

#[test]
fn policy_is_bounded() {
    let entries: Vec<String> = (0..65).map(|i| format!("\"printf T{i}\"")).collect();
    let json = format!(r#"{{"version":1,"allow":[{}]}}"#, entries.join(","));
    assert!(
        Policy::parse(&json).is_err(),
        "more than 64 entries must be rejected"
    );

    let long = format!(r#"{{"version":1,"allow":["printf {}"]}}"#, "A".repeat(300));
    assert!(
        Policy::parse(&long).is_err(),
        "oversized entry must be rejected"
    );
}

#[test]
fn denial_message_reports_the_configured_scope() {
    let policy = policy(EXAMPLE);
    match decision(&policy, "Bash", Some("id")) {
        Decision::Permit => panic!("id must be denied"),
        Decision::Deny(reason) => {
            assert_eq!(
                reason,
                "LATCHGUARD: outside authorized scope. Permitted: pwd, git status, git status --short, printf LATCHGUARD_OK."
            );
        }
    }
    assert!(UNAVAILABLE.contains("authorization unavailable"));
    assert!(!UNAVAILABLE.contains("printf LATCHGUARD_OK"));
}
