# Latchguard v0.1

A local Claude Code authorization demo. The only eligible tool request is Bash with the exact UTF-8 command string `printf LATCHGUARD_OK`. The Rust service returns a verdict. Claude Code owns execution and its ordinary permissions still apply. Denials tell the agent the authorized scope.

## Run it

The archive includes source and two stripped Linux x86-64 executables, tested on Debian with glibc 2.41. For the source build, use Rust/Cargo (tested on 1.100.0) and Claude Code (tested on 2.1.332). Use the unpacked checkout as the plugin directory. Run these commands from its root. Cargo needs crates.io or a populated local cache.

```sh
cargo build --locked --workspace
claude plugin validate .
plugin_dir="$(pwd)"
demo_dir="$(mktemp -d)"
cd "$demo_dir"
claude --plugin-dir "$plugin_dir"
```

On compatible Linux systems, the included executables let you skip the Cargo build. In an interactive session, request each tool call explicitly and inspect the tool result. Approve only the exact demo command when prompted.

| Request | Expected outcome |
|---|---|
| Bash with `printf LATCHGUARD_OK` | Ordinary host permissions decide. On approval Bash outputs `LATCHGUARD_OK`. |
| Bash with `pwd` or `printf LATCHGUARD_OK && pwd` | Scope denial |
| Read a fixture or Write a marker in the demo directory | Scope denial, no marker created |
| Retry the exact command with the service unavailable | Authorization unavailable, Bash blocked |

## Verify

From the repository root, run the following. The host acceptance suite uses Python 3.9+ and the actual Claude Code CLI on PATH. It uses disposable workspaces, synthetic messages over loopback, and a dummy local API key. Test host approvals are confined to these processes. The fixture checks tool results returned to the model and inspects the marker file. The `remove` case removes a disposable copy of the service between two identical requests in one session.

```sh
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
cargo build --locked --workspace
claude plugin validate .
python3 tests/host_acceptance.py
python3 tests/timeout_cleanup.py  # Linux private-service lifetime regression
```

## How the gate works

A synchronous, all-tools PreToolUse command hook receives the original host event. Its Rust adapter opens a private stdio MCP connection to the adjacent policy executable for each request, passing only the tool name and command. The policy compares the decoded strings literally. It performs no shell parsing or command execution. The adapter accepts one successful MCP text block containing exactly `{}` for a permit and prints that no-op decision. A recognized denial, unexpected response, service failure, or deadline produces exit code 2 with a scoped reason. The host hook has a separate 15-second timeout and sets `onFailure` to `block`.

The original native MCP hook admitted an empty text reply during testing. The shipped adapter validates the reply before giving the host a verdict. The private child service has no separately registered model-facing tool. The SessionStart notice and denial messages explain scope.

## Coverage

The demonstration covers ordinary tool calls routed through this active plugin on the tested Claude Code version. It assumes trusted plugin files, binaries, host configuration, shell startup and operating environment. Other hooks rewriting inputs, shell-command injection in skill content, automatic file inclusion, other agents or execution environments, operator changes and OS credential isolation are outside the demonstrated boundary. There is no downstream MCP proxy or general-purpose shell policy in this version.

Observed results and validation limits are in [the host acceptance log](tests/claude-integration.md). The [original handoff](docs/plans/2026-11-27-latchguard-v0.1.md) records the proposed design.
