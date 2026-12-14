# Claude Code acceptance log

Tested 2026-11-27 on Linux x86-64, Claude Code 2.1.332, Rust/Cargo 1.100.0, rmcp 3.12.0. The real host executed tool calls proposed by a deterministic loopback Messages API fixture. The host returned the tool results to that fixture. The ordinary host permission tests used a local approval rule and a separate approval-required session. No human clicked an interactive prompt during this run.

| Case | Observed host result |
|---|---|
| policy | Exact Bash command produced LATCHGUARD_OK. The policy denied pwd, a compound command, Write and Read. No marker file appeared. |
| remove | Same session and exact command twice. First returned LATCHGUARD_OK. After removal of the private MCP executable the retry returned the unavailable denial. |
| host-ask | Host required approval for Bash. With no approval surface the host denied the exact request. |
| missing | Absent service blocked the exact command. |
| missing-hook | Host blocked when the adapter executable was absent. |
| disconnect | Service completed initialization and closed at the tool call. Adapter denied. |
| crash | Child exited with code 1 during the call. Adapter denied. |
| error | MCP error flag caused denial. |
| timeout | Stalled service exceeded the adapter deadline. Adapter denied. |
| malformed | Invalid JSON in a successful text block caused denial. |
| unexpected | An unrelated JSON object caused denial. |
| empty | An empty successful text reply caused denial. |
| explicit-allow | An overriding host permission decision from the peer caused denial. |
| extra-block | A second content block alongside the permit caused denial. |

## Design change observed during implementation

With the handoff's original native mcp_tool hook and onFailure set to block, Claude Code logged the internal authorize invocation and passed the exact command on a successful empty-object reply. A fault peer returning one empty text block ALSO allowed the exact command to execute. A malformed nonempty text reply, unrecognized object, service error, crash, timeout and missing peer all blocked in the native-hook trial. The original route therefore failed the empty-output acceptance condition.

The shipped command hook opens its own private MCP connection and checks the response before emitting host output. The production plugin contains no fault mode. Each fault scenario uses a temporary plugin copy. The positive result plus the same-session removal test exercise the dependency on the Rust service. Direct SDK contract tests separately check the advertised tool and wire-level decisions.

## Build checks

Cargo formatting, Clippy with warnings denied, workspace tests, locked build and local plugin validation passed. The plugin validator warns about missing author metadata. Its separate publication profile also flags missing licensing and icon information. No distribution license or marketplace submission was selected. Interactive prompt presentation, a live model, additional Claude versions and other operating systems were outside this run.

## Timeout cleanup follow-up

The Linux process-lifetime regression failed against the original v0.1 hook. It denied the request with exit code 2, but the private service was still running 200 milliseconds after the hook exited. With Tokio child kill-on-drop enabled, the rebuilt hook denied the same request and the service had terminated at that check. The test accepts a zombie as terminated and makes no assertion about reaping. This follow-up exercised the hook directly. The host results above are from the original acceptance run.
