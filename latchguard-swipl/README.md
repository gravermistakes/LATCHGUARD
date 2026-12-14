# Latchguard v0.2 — SWI-Prolog comparison implementation

This standalone Linux Claude Code plugin reproduces the Rust v0.2 behavior with the same
operator policy and the same decisions. The `PreToolUse` hook opens a private stdio MCP service
for each host event; the service reads `policy.json` at the installation root and compares the
decoded strings. The host keeps its ordinary permission checks and executes eligible requests.
Both entry points are shell launchers that pass fixed arguments and never evaluate event content.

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
- Any other entry invalidates the **whole** policy. Nothing is authorized unless listed.

The policy is re-read and fully re-validated for every decision, from
`<plugin root>/prolog/../policy.json`, so the agent's working directory is never consulted.
`bin/latchguard-mcp` sits in `bin/`, and `target/debug/latchguard-mcp` is also supported when
the comparison harness installs it there; both resolve the same root.

A missing, unreadable, malformed, oversized or unsupported policy makes the service return a
JSON-RPC error. The hook blocks with `LATCHGUARD: authorization unavailable.`

Denials name the configured scope:
`LATCHGUARD: outside authorized scope. Permitted: pwd, git status.`

Authorized capabilities are disclosed on purpose. The session-start notice lists every authorized
command. A denial quotes up to eight entries and adds a count for the rest (`(+N more)`), so an
agent does not retry blindly, spend inference on guesses or probe the boundary. Later work should
make the current capabilities easier to discover; hiding them is not a goal.

At session start, `hooks/scope-notice.sh` prints the same capability list. It asks
`latchguard-mcp --scope`, which loads and validates `policy.json` through the same path the gate
uses. A missing or invalid policy makes the notice state that authorization is unavailable.

## Run

Use a trusted SWI-Prolog installation on PATH with the `process`, `time` and `http/json`
libraries (Debian package `swi-prolog-nox`; tested 9.2.9). Enter `latchguard-swipl` and start
Claude Code with `claude --plugin-dir "$PWD"`. To exercise the hook directly:

```sh
echo '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"pwd"}}' | bin/latchguard-hook
```

The hook reads at most 1 MiB and rejects a larger event as a whole. A permit prints `{}` and
exits 0. A policy denial exits 2 with the scope reminder on stderr.
Missing or invalid authorization exits 2 with the unavailable reminder. The hook consult
deadline is eight seconds, the plugin host timeout is fifteen, and the cleanup handler kills and
reaps the private child.

## Verify

```sh
python3 tests/policy_acceptance.py     # policy matrix, end-to-end through the hook
python3 tests/compare.py ../latchguard
python3 tests/timeout_cleanup.py
python3 ../latchguard/tests/timeout_cleanup.py
# Requires Claude Code 2.1.332 on PATH.
python3 tests/host_acceptance.py
python3 ../latchguard/tests/host_acceptance.py
python3 tests/demonstration.py     # one-session transcript; see ../DEMONSTRATION.md
```

`compare.py` needs the Rust tree at the path given as `argv[1]`, built first with
`cargo build --locked --workspace`. It installs four disposable hook/service pairings with one
shared policy and checks every event, the advertised tool schema, five fail-closed invalid policy
shapes and timings.

The host suites install disposable plugin copies with their own `policy.json`, so policy cases
run through the real CLI. The v0.1 host logs, comparison results and design plan are archived
under `history/v0.1/`; they are provenance, not v0.2 results.

## Coverage

Results establish compatibility on the exercised paths only. The policy is an authorization
input, not an OS sandbox. There is no general shell parser, MCP gateway or downstream
containment guarantee. `TRUSTED-BOUNDARY.md` lists the required trusted inputs and separates
command authorization from containment.
