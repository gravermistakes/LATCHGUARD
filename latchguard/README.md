# Latchguard v0.2 — Rust

A local Claude Code authorization demo with an operator-configured command policy. The
plugin's private MCP service compares the decoded tool name and command string against
`policy.json`. A permit stays the ordinary no-op decision (`{}`), so Claude Code's own
permissions still apply and still decide.

## Policy

`policy.json` lives at the plugin root. The copy in this repository is an **example policy**: it
covers the demonstration commands and the tests, and you replace it for your own task.

```json
{
  "version": 1,
  "allow": ["pwd", "git status", "git status --short", "printf LATCHGUARD_OK"]
}
```

- `version` must be the integer `1`, and the object must have exactly `version` and `allow`.
- `allow` holds exact command strings: at most 64 entries, each at most 128 bytes, no duplicates.
- A repeated key makes the document invalid. An ambiguous policy never authorizes.
- The file must be a regular file of at most 64 KiB. Directories, FIFOs and devices are rejected,
  and the limit applies while reading, not after.
- Supported literal forms are `pwd`, `git status`, `git status --short`, and `printf <token>`
  where `<token>` is one or more ASCII letters, digits or underscores.
- Any other entry invalidates the **whole** policy. There is no partial grant and no fallback.
- Nothing is authorized unless it is listed. An empty `allow` array denies every command.

The policy is re-read and fully re-validated for every decision. It is resolved from the
installation root, never from the agent's working directory:

| Service location | Policy read from |
|---|---|
| `<plugin>/target/debug/latchguard-mcp` or `.../release/` | `<plugin>/policy.json` |
| `<plugin>/bin/latchguard-mcp` | `<plugin>/policy.json` |

A missing, unreadable, malformed, oversized or unsupported policy makes the service return an
MCP error. The hook then blocks the request with `LATCHGUARD: authorization unavailable.`

Denials name the configured scope, for example:
`LATCHGUARD: outside authorized scope. Permitted: pwd, git status.`

Authorized capabilities are disclosed on purpose. The session-start notice lists every authorized
command. A denial quotes up to eight entries and adds a count for the rest (`(+N more)`), so an
agent does not retry blindly, spend inference on guesses or probe the boundary. Later work should
make the current capabilities easier to discover; hiding them is not a goal.

At session start, `hooks/scope-notice.sh` prints the same capability list. It asks
`latchguard-mcp --scope`, which loads and validates `policy.json` through the same path the gate
uses. A missing or invalid policy makes the notice state that authorization is unavailable.

## Build

Rust/Cargo 1.100.0 (tested). Binaries are not committed; build them first.

```sh
cargo build --locked --workspace
```

## Run

Use the checkout as the plugin directory. Run from its root.

```sh
claude plugin validate .
plugin_dir="$(pwd)"
demo_dir="$(mktemp -d)"
cd "$demo_dir"
claude --plugin-dir "$plugin_dir"
```

| Request | Expected outcome |
|---|---|
| Bash with a listed command, such as `printf LATCHGUARD_OK` | Ordinary host permissions decide; on approval the command runs |
| Bash with an unlisted or composed command | Scope denial, no execution |
| Read or Write | Scope denial, no marker created |
| Any request after the service or policy is removed | Authorization unavailable, blocked |

## Verify

Python 3.9+ is used by the host suite, which needs the real Claude Code CLI (tested 2.1.332).
It uses disposable plugin installations with their own `policy.json`, synthetic messages over
loopback, and a dummy local API key.

```sh
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
cargo build --locked --workspace
claude plugin validate .
python3 tests/host_acceptance.py
python3 tests/demonstration.py    # one-session transcript; see ../DEMONSTRATION.md
python3 tests/timeout_cleanup.py  # Linux private-service lifetime regression
```

## How the gate works

A synchronous, all-tools `PreToolUse` command hook receives the original host event. It reads
at most 1 MiB, rejects a larger event as a whole, validates UTF-8, then parses JSON. It opens a
private stdio MCP connection to the adjacent service, passing only the tool name and command. The service loads the policy and
compares the decoded strings literally; it performs no shell parsing and executes nothing.

The adapter accepts exactly `{}` for a permit, or exactly the documented denial object whose
reason starts with `LATCHGUARD: outside authorized scope.`. A recognized denial, an unexpected
reply, a service error or the 8-second deadline produces exit code 2 with a scope or
unavailability message. The host hook has a 15-second timeout and `onFailure: block`. The
private child is started with `kill_on_drop(true)`, so a timed-out request cannot leave it
running.

## Coverage

The demonstration covers ordinary tool calls routed through this active plugin on the tested
Claude Code version. It assumes trusted plugin files, binaries, host configuration and
environment. The policy is an authorization input, not an OS sandbox: raw host tools are not
intercepted outside this hook, and the service runs with the operator's own file permissions.
There is no general shell parser, MCP gateway or downstream containment guarantee.
`TRUSTED-BOUNDARY.md` lists the required trusted inputs and separates command authorization
from containment.

See `tests/host_acceptance.py` for the current cases. The v0.1 acceptance log, comparison
results and design plan are archived under `history/v0.1/`; they are provenance, not v0.2
results.
