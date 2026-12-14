# D07-A — Input validation and resource bounding

| Field | Value |
|---|---|
| Deliverable ID | D07-A (plus the D07-A specification correction) |
| Collaborator | Tally |
| Status | Complete; not merged |
| Branch | `tally/v0.2-command-policy` |
| Baseline | `ab84beb` |
| Commits | `ad1ec41` (failing tests), `174428d` (Rust), `633442d` (SWI), documentation commit after these |
| Artifacts | both plugin trees, `TRUSTED-BOUNDARY.md`, `d07a-evidence/` |
| Inputs | `latchguard-v0.1-rust-swipl-handoff.zip` source tree, Rust 1.100.0, SWI-Prolog 9.2.9, Claude Code 2.1.332 |
| New dependencies | `serde` with `derive` in `latchguard-core`, for the strict policy shape. It was already in `Cargo.lock` as a transitive dependency of `serde_json` and `rmcp`; no new crate version enters the tree. |

## 1. Duplicate policy keys

| Implementation | Before | After |
|---|---|---|
| Rust | `serde_json::Value` kept the last key, so `{"version":1,"allow":[],"allow":["pwd"]}` authorized `pwd` | a strict `serde` struct with `deny_unknown_fields` rejects a repeated or unknown key as a data error |
| SWI | `dict_create/3` raises `duplicate_key/1`, which the policy reader already caught | unchanged behavior, now covered by tests |

Both parsers reject a repeated `version` or `allow` key, whatever its position or value. The
whole policy becomes unavailable and the hook blocks; no partial grant is possible.

Evidence: `R1-red-hook.txt` shows the Rust hook permitting `pwd` with a duplicate-key policy
before the fix. `F1-rust.txt` (`duplicate_object_keys_are_rejected`,
`duplicate_policy_keys_are_unavailable`) and `F2-swipl.txt` (`policy-duplicate-key`,
`policy-duplicate-version`) pass after it. `F5-compare.txt` and `T2-compare-rerun.txt` show the
duplicate-key policy blocked in all four hook/service pairings.

## 2. Event size

Both hooks now read at most 1 MiB plus one byte. One byte over the limit rejects the whole event
before UTF-8 validation or JSON parsing, so a truncated prefix is never parsed.

- Rust: `read_event` reads through `Take(MAX_EVENT_BYTES + 1)` and rejects a longer buffer.
- SWI: `read_event/1` uses `read_string/3` with a limit of 1 MiB + 1 and rejects a longer string.

The limit used to be applied by truncation only: a complete event padded past 1 MiB parsed as a
valid permit. `R1-red-hook.txt` and `R2-red-swipl.txt` record that before the fix. Boundary tests
cover exactly 1 MiB (permitted) and 1 MiB + 1 (unavailable) in both implementations, including
`event-at-limit` and `event-over-limit` in `compare.py`.

## 3. Bounded policy reads and file types

| Rule | Rust | SWI |
|---|---|---|
| Regular file only | `metadata().is_file()` before `File::open` | `exists_file/1` before `open/4` |
| Limit enforced during read | `Take(MAX_POLICY_BYTES + 1)`, then a length check | `read_string/3` with 64 KiB + 1, then a length check |
| 64 KiB boundary | 65,536 bytes accepted, 65,537 rejected | the same |

`exists_file/1` is true only for a regular file or a symlink to one; a directory, FIFO or device
fails before `open/4`. That matters: in the old SWI code a FIFO policy made the hook block on
open. Directory and FIFO policies are now covered in `F1-rust.txt`, `F2-swipl.txt`
(`policy-directory`, `policy-fifo`) and as the `directory` policy fault in `compare.py`.

A FIFO test is skipped only if `mkfifo` is unavailable (non-Unix).

## 4. Trusted boundary

New `TRUSTED-BOUNDARY.md` states:

- the five trusted inputs: policy file, plugin files, host configuration, executable resolution
  and execution environment;
- what the validation guarantees: per-decision re-read, strict shape, regular file, literal
  comparison, bounded event;
- what it does not: no sandbox, no interception outside the hook, no protection against a change
  to a trusted input, no guarantee about the permitted command itself;
- the distinction between command authorization and containment.

Both READMEs link it and state the limits.

## 5. Intermittent timeout

The D05 record: one `compare.py` run hit the 12-second subprocess timeout in the
swipl-hook/rust-service pairing; three later runs passed. No cause was found.

Bounded investigation, with no code change for it:

- `T-timeout-investigation.txt`: the swipl-hook/rust-service pairing, all 52 hook cases, 6
  rounds, 312 timed invocations. Slowest 1,621.9 ms (the 1 MiB `event-at-limit` case, which pays
  a large pipe write). Zero invocations over 2 s, 5 s or 12 s.
- `T2-compare-rerun.txt`: a second complete `compare.py` run, green.
- `F5-compare.txt`: the first complete run in this milestone, green.

The anomaly did not recur in 312 timed invocations or two complete comparison runs. Fresh-hook
latency still varies between runs: SWI p95 was 366.7 ms in `F5` and 105.0 ms in `T2`, Rust p95
13.4 ms and 3.9 ms. That spread is much smaller than the 12-second stall and I did not find its
source. The stall stays unexplained and is not dismissed.

## 6. Specification correction

Removed the statement that an operator-configurable disclosure level is planned. Neither README
nor `D05-REPORT.md` presents concealment as future work any more. Both READMEs now say that
authorized capabilities are disclosed on purpose — in the denial and in the session-start scope
notice — to reduce futile retries, wasted inference and boundary probing, and that later work
should make current capabilities easier to discover rather than hide them. Denial messages and
scope notices are unchanged.

## 7. Verification

| Check | Result | Evidence |
|---|---|---|
| `cargo fmt --all -- --check` | pass | `F1-rust.txt` |
| `cargo clippy --locked --workspace --all-targets -- -D warnings` | pass | `F1-rust.txt` |
| `cargo test --locked --workspace` | 27 pass (8 core, 15 hook, 4 MCP wire) | `F1-rust.txt` |
| `cargo build --locked --workspace` | pass | `F1-rust.txt` |
| `claude plugin validate .` (both trees) | pass | `F1-rust.txt`, `F2-swipl.txt` |
| SWI policy acceptance | 36 pass | `F2-swipl.txt` |
| Timeout cleanup, Rust hook | pass | `F1-rust.txt` |
| Timeout cleanup, SWI hook and Rust hook under SWI | pass | `F2-swipl.txt` |
| Host acceptance, Rust tree | 19/19 | `F3-host-rust.txt` |
| Host acceptance, SWI tree | 19/19 | `F4-host-swipl.txt` |
| `compare.py`, run 1 | 52 cases × 4 pairings, 4 policy faults × 4 pairings, walk pass | `F5-compare.txt` |
| `compare.py`, run 2 | the same, green | `T2-compare-rerun.txt` |

Red before green: `ad1ec41` adds the tests and fails on the baseline (`R1-red-hook.txt`: 2 of 15
hook tests fail, `duplicate_policy_keys_are_unavailable` and
`event_over_the_limit_is_rejected_entirely`; `R2-red-swipl.txt`: the oversized event is
permitted). `R1` and `R2` were produced before either fix.

## 8. Limitations

- Duplicate-key rejection in SWI relies on `dict_create/3` inside `atom_json_dict/3`. It is not an
  independent check in `policy.pl`, so a future SWI change to that conversion could weaken it.
  The acceptance test would then fail.
- The Rust strict shape covers the whole document because no other object shape is accepted;
  nested objects and unknown keys are data errors, so a nested duplicate cannot occur in a valid
  policy.
- The event limit is exercised with a complete event padded by whitespace. Other oversized
  shapes take the same read path, but only this shape is tested.
- File-type rejection is tested for a directory and a FIFO. Devices are rejected by the same
  regular-file check but are not tested.
- The bounded read protects against a file that grows after the metadata check; the test suite
  does not race a writer against the reader.
- Host acceptance cases did not change. They cannot send an oversized event through the host, so
  the size limit is covered by the hook tests and `compare.py` only.
- The 12-second stall from D05 stays unexplained. This investigation bounds the current
  behavior, not the original cause.

## 9. Reproduce

```sh
export PATH=/tmp/d03/bin:/tmp/d03/cargo/bin:$PATH   # SWI launcher and Rust toolchain
cd latchguard && cargo fmt --all -- --check && cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace && cargo build --locked --workspace && claude plugin validate .
python3 tests/host_acceptance.py && python3 tests/timeout_cleanup.py
cd ../latchguard-swipl
python3 tests/policy_acceptance.py && python3 tests/timeout_cleanup.py
python3 ../latchguard/tests/timeout_cleanup.py
python3 tests/compare.py ../latchguard
python3 tests/host_acceptance.py
```
