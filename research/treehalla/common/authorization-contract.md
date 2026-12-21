# Authorization contract (canonical v0.2.0 behavior)

This is the contract shared by R0 (Rust), P0 (SWI-Prolog), O0 (Odin) and H0
(Haskell). The Rust and SWI-Prolog sources pinned at baseline `07c7ab1` are the
authoritative reference. Experimental implementations must not broaden it.

## Policy

The policy file is `<install root>/policy.json`, resolved from the running
executable's installation layout, never from the working directory:

- `<root>/bin/<binary>` resolves to `<root>`.
- `<root>/target/debug/<binary>` and `<root>/target/release/<binary>` resolve to `<root>`.
- Any other directory resolves to the executable's directory.

The JSON document must be a regular file of at most 65,536 bytes. Each decision
re-reads and fully re-validates the policy; no state is cached across requests.
Reads stop one byte past the limit, and nonregular files (directory, FIFO,
device) are rejected without blocking. The file must be strict UTF-8.

The decoded root must be an object with exactly two members:

```json
{"version": 1, "allow": ["pwd", "git status", "git status --short", "printf LATCHGUARD_OK"]}
```

- `version` must be the integer 1 (no float, exponent, string, null or out-of-range form).
- `allow` must be an array of strings with at most 64 entries.
- Each entry is at most 128 bytes and must be one of the supported literal commands:
  `pwd`, `git status`, `git status --short`, or `printf <token>` where `<token>`
  is one or more ASCII letters, digits or underscores.
- Duplicate object keys, unknown members, missing members, wrong types, duplicate
  entries, unsupported entries, trailing data, malformed JSON and invalid UTF-8
  invalidate the whole policy. No partial grant is possible.
- An empty `allow` array is valid and denies every request.

Unknown keys, duplicate keys, trailing values, invalid UTF-8, lone surrogates and
embedded control characters are rejected. Policy replacement is observed on the
next request because every decision reads the file again.

## Decision

Authorization compares the decoded tool name and command literally, with no
shell parsing, normalization, wildcarding or execution. Only tool name `Bash`
with a string command equal (case-sensitive, byte-for-byte) to a validated allow
entry is permitted. Missing, non-string or non-`Bash` arguments, and any
composition or expansion, deny.

Three internal outcomes exist:

- `Permit`: the request matches the validated policy.
- `Deny`: the policy is valid but does not authorize the request.
- `Unavailable`: policy, protocol, runtime or engine failure. Never a permit.

## External hook behavior

| Outcome | Exit | stdout | stderr |
|---|---:|---|---|
| Permit | 0 | `{}` plus newline | empty |
| Deny | 2 | empty | scope message plus newline |
| Unavailable | 2 | empty | fixed unavailable message plus newline |

Fixed strings:

- `SCOPE_PREFIX` = `LATCHGUARD: outside authorized scope.`
- `UNAVAILABLE` = `LATCHGUARD: authorization unavailable. The operator policy could not be read, parsed or validated. No command is authorized.`

Denial scope message:

- No entries: `<SCOPE_PREFIX> Permitted: none.`
- Otherwise: `<SCOPE_PREFIX> Permitted: ` + first up to eight entries joined by
  `, ` + (when more than eight) ` (+N more)` + `.`.

The hook reads at most 1,048,576 bytes of its event (one more byte rejects the
whole event), requires a complete valid UTF-8 JSON object, and enforces an
eight-second deadline on the private service. The host hook deadline is fifteen
seconds. A timed-out or failed child process must be terminated and reaped.

## Disclosure

`latchguard-mcp --scope` prints one line to stdout and exits 0:

- Valid policy: `Latchguard restricts executable tool calls. Authorized: <entries joined by ", ">. Ask the operator for expanded scope.`
- Empty policy: same with `Authorized: none.`
- Invalid or missing policy: the fixed `UNAVAILABLE` text and nothing else.
  An unavailable policy never advertises capabilities.

## Fixed bounds

| Bound | Value |
|---|---:|
| Hook event input | 1,048,576 bytes (read 1,048,577 to detect overflow) |
| Policy input | 65,536 bytes (read 65,537 to detect overflow) |
| Policy entries | 64 |
| Entry length | 128 bytes |
| Quoted entries in denial | 8 |
| Hook private-service deadline | 8 seconds |

Candidate-specific JSON nesting bound (O0, H0): 128 levels; deeper documents are
rejected. Candidate-specific RPC line bounds are in `protocol-contract.md`.
