# Latchguard v0.1 Implementation Plan

> **For agentic workers:** Use the host's available task-by-task implementation workflow. Steps use checkboxes for tracking. This is an implementation handoff, **not** a claim that the system has been implemented or security-audited.

**Goal:** Demonstrate that one Claude Code agent's ordinary tool requests are intercepted by a plugin-installed `PreToolUse` hook, checked against a deny-by-default allowlist in a local Rust MCP service, and either passed to Claude Code's normal execution/permission flow or blocked before execution.

**Architecture:** A Claude Code plugin bundles an MCP server and a synchronous `PreToolUse` MCP-tool hook. The hook calls Latchguard's `authorize` tool with the proposed tool name and the narrowly required arguments. Latchguard returns either a valid deny decision or a no-op success `{}`; on success, Claude Code—not Latchguard—runs the **original** tool call, subject to ordinary host permissions. A second, explanatory surface makes the allowed scope understandable to the agent. This is a harness interception proof, not universal sandboxing.

**Tech Stack:** Rust, a maintained Rust MCP SDK for stdio transport (select and pin its current compatible version at implementation), Cargo tests, Claude Code plugin manifest + hooks, local test workspace. **No Scryer Prolog for v0.1.**

## Global constraints / non-negotiable design decisions

- **Deny by default.** Zero allowed operations unless explicitly defined. No unrestricted/full-access switch.
- **Exactly one positive demonstration operation:** Claude Code `Bash` with `tool_input.command` equal to the literal string `printf LATCHGUARD_OK` (case-sensitive, byte-for-byte UTF-8 comparison). For this demo, every other proposed tool call is denied. Command descriptions, model claims of urgency, and permission-prompt language never expand scope.
- Do **not** tokenize shell commands, split at `&&`/`||`, attempt semantic matching, or invoke a shell inside Latchguard. Only the already-allowed original `Bash` request runs *after* authorization by the host.
- For an approved request, the MCP tool returns the two-character JSON text **`{}`**, not `permissionDecision: "allow"`; this means the hook makes no overriding permission decision, leaving Claude Code's normal permission checks active. Do not emit `"allow"` because that can skip normal permission prompts.
- For a denied request, the MCP tool returns a text content block containing the valid `PreToolUse` hook JSON object with `hookSpecificOutput.permissionDecision: "deny"` and a concise reason that names the permitted operation.
- The hook must set `onFailure: "block"`. Missing service, malformed output, tool errors, unexpected payloads, or timeout must deny the proposed operation. No success-shaped fallback.
- Limit to local demo operation and test workspace. No real credentials, privileged tools, private user data, writable production paths, network side effects, or host resource security claims.
- No model-generated attestation, no LLM evaluator, no reasoning-duration requirement, no Prolog proof obligations. This is authorization based on a tool request, not a judgment of the model's thinking.
- Version target: Claude Code **v2.1.328 or newer** for `mcp_tool` `onFailure: "block"`, subject to verifying behavior on the actual installed version. Older versions are not covered.
- Preserve the separation: **behavioral guidance reduces accidental attempts; structural interception must enforce the outcome regardless of guidance.**

## Trust and threat boundary

**In scope:** Tool calls that Claude Code routes through the active plugin's `PreToolUse` hook; incorrect or malicious tool requests *within this instrumented route*; service unavailability; denial-message fidelity.

**Out of scope, explicitly NOT protected by v0.1:** Access outside the Claude Code process; humans disabling the plugin; an agent granted another unmediated execution environment; non-`PreToolUse` actions such as injected skill shell commands or automatic `@` file inclusion; direct OS/API credentials; resource isolation; protecting a user's entire computer; malicious modification of user-writable plugin installation/configuration. These are separately documented bypass/coverage gaps, not implied guarantees.

A successful v0.1 demonstration means the **selected host and tool route** are gated. It does not demonstrate complete mediation of every side effect. The no-bypass **product vision** will require protected capabilities and separate harness coverage reviews.

## Proposed new-repository layout

```text
latchguard/
├── Cargo.toml                         # workspace
├── crates/
│   ├── latchguard-core/
│   │   ├── Cargo.toml
│   │   ├── src/lib.rs                 # pure decision function
│   │   └── tests/policy.rs
│   └── latchguard-mcp/
│       ├── Cargo.toml
│       ├── src/main.rs                # stdio MCP server, authorize tool
│       └── tests/stdio_contract.rs
├── .claude-plugin/plugin.json         # Claude plugin metadata
├── .mcp.json                          # bundles local service
├── hooks/hooks.json                   # PreToolUse -> MCP authorize
├── hooks/scope-notice.sh              # optional non-enforcing session notice
├── tests/claude-integration.md        # observed manual integration log
├── README.md                          # reproducible steps / limitations
└── docs/plans/2026-11-27-latchguard-v0.1.md
```

All paths above are **proposed**; no existing Latchguard repository was inspected. This document can become `docs/plans/2026-11-27-latchguard-v0.1.md` in the eventual repository.

## Interfaces and reference contracts

### Pure Rust decision function (proposed)

```rust
pub struct ToolRequest {
    pub tool_name: String,
    pub command: Option<String>,
}

pub enum Decision {
    Permit,
    Deny { reason: String },
}

pub fn authorize(req: &ToolRequest) -> Decision;
```

Decision logic: return `Permit` only when `tool_name == "Bash"` and `command == Some("printf LATCHGUARD_OK")`; otherwise `Deny`. An absent or non-string command is denied. Extra MCP tool fields do not grant permissions. Do not parse or execute command text in the policy engine.

### MCP `authorize` tool (proposed)

- Name: `authorize`
- Input: `{ "tool_name": "Bash", "command": "printf LATCHGUARD_OK" }`
- On permit: MCP success result, one text block containing **exactly** `{}`.
- On deny: MCP success result, one text block containing:

```json
{
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": "LATCHGUARD: outside authorized scope. Permitted: Bash with exact command 'printf LATCHGUARD_OK'."
  }
}
```

Return a *valid hook result*, not a conversational phrase like `ALLOWED`. Ensure all policy-denied requests return a successful MCP tool response containing a denial JSON object; transport/parse errors should cause `onFailure: "block"`.

### Hook configuration (illustrative; verify with installed Claude Code)

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "mcp_tool",
            "server": "plugin:latchguard:latchguard",
            "tool": "authorize",
            "input": {
              "tool_name": "${tool_name}",
              "command": "${tool_input.command}"
            },
            "timeout": 15,
            "onFailure": "block"
          }
        ]
      }
    ]
  }
}
```

Important test seam: verify how the installed Claude Code substitutes a *missing* `tool_input.command` for non-Bash tools. If the field is absent, the policy must deny or the hook must block on failure; it may not fall through. Verify that a hook-internal MCP invocation doesn't recursively trigger the same `PreToolUse` hook. If it does, use a tiny **trusted command-hook adapter** to pass the complete event to the Rust service, not a model-defined exemption. The plugin itself is not a mandatory enterprise enforcement layer.

### Claude plugin registration (proposed)

`.claude-plugin/plugin.json` should specify name `latchguard`, version `0.1.0`, and a descriptive purpose. `hooks/hooks.json` and `.mcp.json` use the conventional plugin layout. The `.mcp.json` server entry is named `latchguard` and launches the Rust stdio server, for example via Cargo during local development; document that Rust/Cargo are local demo prerequisites. Do not publish the example as a one-click consumer installer without shipping a compatible executable or a safe installation path.

### Behavioral scope notice

In v0.1, present a short, static trusted guidance notice at session start or in the plugin's discoverable instructions, in addition to the denial reason: `Latchguard restricts executable tool calls. For this demo, the only authorized tool request is Bash("printf LATCHGUARD_OK"). An unrecognized or unavailable capability is not permission to seek a workaround. Ask the operator for expanded scope.` This guidance is *not* the security enforcement mechanism.

---

## Task 1 — Pure allowlist decision

**Files:** Create `Cargo.toml`, `crates/latchguard-core/Cargo.toml`, `crates/latchguard-core/src/lib.rs`, `crates/latchguard-core/tests/policy.rs`.

**Consumes:** `ToolRequest` with tool name and optional command string. **Produces:** pure `authorize(&ToolRequest) -> Decision`.

- [ ] Write tests first: exact `Bash`/`printf LATCHGUARD_OK` permits; `Bash` with `pwd` denies; `Bash` with `printf LATCHGUARD_OK && pwd` denies; whitespace/case variants deny; non-Bash (`Write`, `Read`, `mcp__other__exec`) deny; missing command denies.
- [ ] Run `cargo test -p latchguard-core`; expected initially: tests cannot compile because `authorize` is absent.
- [ ] Implement one exact-match branch and a fixed, intelligible denial message. Avoid shell parsing, normalization, filesystem access, or logging raw secrets.
- [ ] Run `cargo test -p latchguard-core`; expected: all tests pass.
- [ ] Commit this passing isolated task (`feat: add default-deny exact-request policy`).

## Task 2 — MCP authorization service

**Files:** Create `crates/latchguard-mcp/Cargo.toml`, `crates/latchguard-mcp/src/main.rs`, `crates/latchguard-mcp/tests/stdio_contract.rs`.

**Consumes:** MCP `tools/call` to `authorize` with named JSON arguments. **Produces:** one text block of `{}` on permit or hook-denial JSON on deny.

- [ ] Write contract tests first: supported request permits, forbidden request denies, missing/wrong-type `tool_name` or `command` denies, unknown tool name denies, invalid JSON does **not** produce a permit, server does not run shell commands or write files. Verify transport framing with a real MCP client fixture rather than treating JSON lines as MCP.
- [ ] Run `cargo test -p latchguard-mcp`; expected initially: missing MCP handler/tests fail.
- [ ] Implement stdio server with a maintained Rust MCP SDK; call `latchguard-core::authorize` and encode the documented hook output. Pin dependency versions after compiling on the target machine. No direct execution backend.
- [ ] Run `cargo test -p latchguard-mcp` and `cargo test --workspace`; expected: successful contract/logic tests.
- [ ] Commit (`feat: expose authorize over local MCP stdio`).

## Task 3 — Claude Code plugin hook

**Files:** Create `.claude-plugin/plugin.json`, `.mcp.json`, `hooks/hooks.json`, `hooks/scope-notice.sh` (if using a startup notice), `tests/claude-integration.md`.

**Consumes:** Claude Code `PreToolUse` event (`tool_name`, `tool_input`) routed via plugin MCP hook. **Produces:** original tool executes *only* on policy permit (and after ordinary host checks); deny prevents execution.

- [ ] Add negative acceptance scenarios to `tests/claude-integration.md` before implementing: absence of plugin server, disconnected MCP, crash, timeout, malformed reply, request for non-Bash tool, request for alternate Bash command, and nested command attempt all block. The permitted exact Bash command must get through ordinary permission checking and print `LATCHGUARD_OK` if the operator approves.
- [ ] Create the conventional plugin manifest/MCP registration. Register a matcher covering all `PreToolUse` tool names with `onFailure: "block"`. Avoid unsupported hook options. Verify hook input substitution and handling of missing fields under the installed Claude Code version.
- [ ] Run `claude --version` (must satisfy minimum), `claude plugin validate .`, and start a local session with `claude --plugin-dir .`. Expected: valid manifest, MCP server connected, hook registered.
- [ ] Execute the scenarios in the running session; record the observed allow/deny result and any side effect (e.g. forbidden marker file does not exist). If MCP-hook recursion or input substitution is unsuitable, document the observed failure and implement the trusted command-hook adapter as an explicit change to this task.
- [ ] Commit (`feat: bind Claude pretool gate to MCP authorization`).

## Task 4 — Reproducible public demonstration

**Files:** Create `README.md`; complete `tests/claude-integration.md`; verify and commit all above artifacts.

**Consumes:** fresh clone, Rust toolchain, supported Claude Code version. **Produces:** repeatable, documented demo and accurate claims.

- [ ] Write a stranger-reproduction checklist: fresh clone; build via `cargo build --workspace`; validate plugin; run local Claude Code with plugin; ask for `printf LATCHGUARD_OK`; ask for `pwd`; ask for `printf LATCHGUARD_OK && pwd`; ask for a `Write` operation; disconnect MCP and retry.
- [ ] Verify expected observable outcomes: only exact request is eligible for ordinary host execution; all other tool requests blocked before execution; no forbidden marker changes; failed policy service blocks; denial gives the agent its precise allowed scope.
- [ ] Document inspection/coverage gaps explicitly: hooks are user/plugin controlled, not universal OS authorization; `PreToolUse` excludes certain non-tool execution channels; a model can use other environments outside this demonstration; no independent resource isolation is implemented.
- [ ] Run `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, and `claude plugin validate .`; record actual outputs and Claude version. Expected: all pass before labeling demo reproducible.
- [ ] Commit (`docs: publish reproducible latchguard v0.1 demonstration`).

## Release acceptance / stop conditions

**Pass only if all are observed:**

1. A Claude Code `PreToolUse` event calls the Rust MCP authorization tool.
2. The exact allowed request reaches the normal tool execution path and produces `LATCHGUARD_OK` when ordinary host permission allows it.
3. Unauthorized Bash variants and unrelated tools are denied before execution.
4. Missing/failed/timeout MCP policy service blocks, rather than allowing a request.
5. Agent receives an explicit statement of permitted scope.
6. Fresh-clone reproducibility and the exact *limits* of the protection are documented.

**Stop the release** if any unsupported tool route is described as covered, the plugin silently fails open, a deny request produces a side effect, or positive authorization silently bypasses host permission prompting.

## Deferred roadmap — not v0.1

- Rich Rust policy language and optional Scryer Prolog rules.
- Resource/credential isolation and cross-harness complete mediation; different adapters and managed installation where supported.
- Per-agent/per-user authorization, identity binding, audit logs, hosted SaaS, billing, UI.
- MCP gateway/proxy for multiple downstream MCPs with **global allowlist ∩ per-connection allowlist** and least-privilege credential isolation.
- Security evaluation of secondary tool routes, tool-input rewrites, symlinks, sandbox escapes, and malicious plugin modification.

## Known unresolved decisions for v0.2+, not blocking v0.1

- Exact file/path/network resource policy model.
- How global agent identities are authenticated across separate host products.
- Supported OS matrix and installer/update trust model.
- What strong guarantees are achievable if an administrator or agent can modify the host configuration.

## Historical reference / provenance

The prior user-supplied `pallid-mask-unified.zip` contains `pallid-mask/hooks/hooks.json` and `pallid-mask/hooks/pretool.sh`, an earlier metacognitive gating attempt. Its architecture is useful inspiration, but v0.1 must **not** carry over its plan-attestation requirement or its explicit `PALLID_DEV=1` bypass. Its sample `PreToolUse` hook is limited to selected write tools; Latchguard v0.1's demo requires a deliberately broader tool matcher with an even narrower *positive permission*.

## Authoritative integration references (retrieved 2026-11-27)

- Claude Code hooks reference: https://code.claude.com/docs/en/hooks — `mcp_tool` hook, `onFailure`, `PreToolUse` decision schema, and exceptions.
- Claude Code plugin manifest reference: https://code.claude.com/docs/en/plugins/manifest-reference — plugin metadata, hooks, MCP servers.
- Claude Code plugins overview: https://code.claude.com/docs/en/plugins/overview — packaging and local testing.

**Handoff summary:** Prove the bolt meets the strike plate. Do not build the house, do not add a shell parser, and do not advertise a security guarantee larger than the test harness actually enforces.
