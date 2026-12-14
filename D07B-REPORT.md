# D07-B — Final corrections before the functionality freeze

| Field | Value |
|---|---|
| Deliverable ID | D07-B |
| Collaborator | Tally |
| Status | Complete; not merged |
| Branch | `tally/v0.2-command-policy` |
| Baseline | `9e182aa` |
| Commits | `2920e44` (array rejection, scope notice, trusted boundary), final evidence/docs commit after it |
| Artifacts | both plugin trees, `hooks/scope-notice.sh`, `TRUSTED-BOUNDARY.md`, `d07b-evidence/` |
| New dependencies | none |
| Command catalog | unchanged: `pwd`, `git status`, `git status --short`, `printf <token>` |

## 1. Positional policy arrays

The concern was real. Serde derives a named struct's deserializer through `deserialize_struct`,
and `serde_json` accepts the sequence form for it. On the baseline, `Policy::parse("[1,[\"pwd\"]]")`
returned a valid policy with `pwd` allowed.

The regression test `sequence_representation_is_not_a_policy` covers `[1,["pwd"]]`,
`[1,["printf LATCHGUARD_OK"]]`, `[1,[]]` and `[1,["pwd"],"extra"]`. It failed on the baseline
(`R2-red-after-notice.txt`: 1 of 10 core tests failed).

The fix requires a JSON object before the strict shape is read:

```rust
let value: serde_json::Value = serde_json::from_str(text).map_err(|_| PolicyError::Malformed)?;
if !value.is_object() {
    return Err(PolicyError::Malformed);
}
let raw: RawPolicy = serde_json::from_str(text).map_err(...)?;
```

The object check runs first; the strict `serde` pass still catches duplicate and unknown keys.
SWI needed no change: `parse/2` returns a dict, and `is_dict/1` rejects the array. Parity is now
covered at four levels: core test, hook test (`scope_notice_reports_unavailable_without_a_valid_policy`
includes the array), SWI acceptance (`scope-array`), and the `array-policy` fault in all four
`compare.py` pairings.

## 2. Session-start scope notice

The notice is now derived from the validated policy, with no second parser.

- Both services have a `--scope` mode: `latchguard-mcp --scope` prints the notice and exits 0.
  It calls the existing `load_policy()` and `Policy::parse`, so the same validation, the same
  regular-file rule and the same 64 KiB bound apply.
- `latchguard_core::notice` holds the text, next to `scope_message`, so both implementations
  produce identical output. The SWI version is `policy:scope_notice/1`.
- `hooks/scope-notice.sh` (same file in both trees) finds the service, runs `--scope`, and falls
  back to the unavailability text if no executable is present. The SWI launcher now forwards
  arguments (`-- "$@"`) so `--scope` reaches `mcp.pl`.

Output with the example policy:

```
Latchguard restricts executable tool calls. Authorized: pwd, git status, git status --short, printf LATCHGUARD_OK. Ask the operator for expanded scope.
```

An empty `allow` prints `Authorized: none.`. A missing, unreadable, malformed, oversized,
duplicate-key, array or unsupported policy prints exactly the `LATCHGUARD: authorization
unavailable.` text, so the notice never advertises a command the gate would not permit. The text
keeps the original first and last sentences; only the middle sentence changed, from "Only
commands listed in the operator policy (policy.json) are authorized" to the actual list.

## 3. Trusted boundary

`TRUSTED-BOUNDARY.md` now opens with the required text:

> LATCHGUARD enforces operator-defined capability boundaries at the point of tool invocation. Its
> current implementation does not impose additional runtime restrictions on authorized processes.
> Process isolation remains the responsibility of the host execution environment.

Added:

- a capability-boundary versus runtime-isolation table: the question each answers, the owner, the
  mechanism, the lifetime and the result;
- an explicit statement that a permit adds no seccomp filter, namespace, container, resource limit
  or privilege drop;
- an access-control requirement for every trusted input, not ownership alone: no write, replace,
  rename or delete right for the agent's effective identity, including group and ACL grants, and
  a `PATH` the agent cannot influence;
- a revocation section: a policy change applies to subsequent decisions, never retroactively; an
  authorized process keeps running; stopping it is the host's or operating system's job. The same
  rule applies to removing the plugin or a binary;
- the guarantees now include the object requirement and the notice behavior.

## 4. Verification

| Check | Result | Evidence |
|---|---|---|
| `cargo fmt --all -- --check` | pass | `F1-rust.txt` |
| `cargo clippy --locked --workspace --all-targets -- -D warnings` | pass | `F1-rust.txt` |
| `cargo test --locked --workspace` | 31 pass (10 core, 17 hook, 4 MCP wire) | `F1-rust.txt` |
| `cargo build --locked --workspace` | pass | `F1-rust.txt` |
| `claude plugin validate .` (both trees) | pass | `F1-rust.txt`, `F2-swipl.txt` |
| SWI policy acceptance | 41 pass, including 5 notice cases | `F2-swipl.txt` |
| Timeout cleanup, Rust hook | pass | `F1-rust.txt` |
| Timeout cleanup, SWI hook and Rust hook under SWI | pass | `F2-swipl.txt` |
| Notice script, both trees | prints the expected list, exit 0 | `F1-rust.txt`, `F2-swipl.txt` |
| Host acceptance, Rust tree | 19/19 | `F4-host-rust.txt` |
| Host acceptance, SWI tree | 19/19 | `F5-host-swipl.txt` |
| `compare.py` | 52 cases × 4 pairings; 5 policy faults × 4 pairings; identical notice text | `F3-compare.txt` |

Red before green: `R1-red-rust.txt` (missing `notice` and the failing helper), then
`R2-red-after-notice.txt` (the array test fails on the baseline parser), then `R2-rust-fix.txt`
(all 31 pass). `R3-swipl-after.txt` records the SWI notice cases, which the SWI change then made
green in `F2-swipl.txt`.

## 5. Limitations

- The host acceptance suites run the session-start hook, but they assert only tool results. They
  do not assert that the notice text reaches the model. Delivery is checked at the service level
  (`--scope`, unit and hook tests) and by parity, not end to end through the host.
- `--scope` starts the whole service process to print one line. On this machine it took about
  4.5 ms for Rust and about 115 ms for SWI. A missing or non-executable service makes the script
  print the unavailability text without starting anything.
- The notice lists up to 64 entries of up to 128 bytes. That is the policy bound, so a full policy
  produces a notice of roughly 8 KiB in the session context. No separate notice cap was added,
  because disclosing the actual list is the requirement.
- The SWI launcher now forwards arguments. Only `--scope` is read; other arguments are ignored by
  `mcp.pl` and still start the normal JSON-RPC loop.
- The array rule applies to the top-level document. Nested objects and arrays are rejected by the
  strict shape anyway, so no other positional form can authorize.

## 6. Reproduce

```sh
export PATH=/tmp/d03/bin:/tmp/d03/cargo/bin:$PATH
cd latchguard && cargo fmt --all -- --check && cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace && cargo build --locked --workspace && claude plugin validate .
sh hooks/scope-notice.sh && python3 tests/host_acceptance.py && python3 tests/timeout_cleanup.py
cd ../latchguard-swipl
sh hooks/scope-notice.sh && python3 tests/policy_acceptance.py
python3 tests/timeout_cleanup.py && python3 ../latchguard/tests/timeout_cleanup.py
python3 tests/compare.py ../latchguard && python3 tests/host_acceptance.py
```
