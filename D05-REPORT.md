# LATCHGUARD — D05 v0.2 Command Policy

**Deliverable ID:** D05
**Collaborator:** Tally
**Status:** **COMPLETE**

The v0.2 demonstrator replaces the hardcoded predicate with an operator policy of exact
commands, in both implementations, and keeps every v0.1 test green. No generalized shell
parser, gateway, dashboard, Scryer port or OS sandbox was added.

---

## 1. Branch and commits

Branch: `tally/v0.2-command-policy`, based on the D03 commit so the archives, D03 report,
evidence and reproduction script stay intact. `main` was not changed or merged.

| Commit | Step | Content |
|---|---|---|
| `e576d49` | A + B | Import `latchguard/` and `latchguard-swipl/` unchanged from the authoritative archive |
| `075449b` | C | Failing regression tests for configurable authorization |
| `3d3f151` | D | Rust policy loading and authorization |
| `420f568` | E | Equivalent SWI-Prolog behavior |
| `73b3f29` | F | Host, fault, interoperability and layout test updates |
| `git log -1` | G | This report, evidence, README and reproduction updates |

Implementation diff: `git diff 5e4e838..tally/v0.2-command-policy -- latchguard latchguard-swipl`
(the first import commit adds the unchanged source; later commits carry the change).
The changed behavior is in four files: `latchguard/crates/latchguard-core/src/lib.rs`,
`.../src/main.rs`, `.../src/bin/latchguard-hook.rs`, and
`latchguard-swipl/prolog/{policy, mcp, hook, wire}.pl`.

## 2. Artifacts

| Artifact | Path |
|---|---|
| Rust implementation and tests | `latchguard/` |
| SWI-Prolog implementation and tests | `latchguard-swipl/` |
| Example policy (Rust) | `latchguard/policy.json` |
| Example policy (SWI) | `latchguard-swipl/policy.json` |
| Test transcripts (final run) | `d05-evidence/G1-rust.txt`, `d05-evidence/G2-swipl.txt` |
| Red-then-green evidence | `d05-evidence/C-red-*.log ` against `D-rust-test.log`, `E-swipl-policy.log` |
| Interoperability and timing report | `d05-evidence/G2-swipl.txt` (JSON block) |
| Historical D03 material | `D03-VERIFICATION-REPORT.md`, `d03-evidence/`, both zip archives |
| Historical v0.1 evidence | `history/v0.1/` (host log, comparison results, design plan) |

## 3. Inputs and versions

| Item | Value |
|---|---|
| Source | `latchguard-v0.1-rust-swipl-handoff.zip`, 37/37 checksums (D03) |
| OS | Ubuntu 24.04.5, Linux 7.0.0-38, x86_64, glibc 2.39 |
| Rust / Cargo | 1.100.0 |
| SWI-Prolog | 9.2.9 (unpacked Debian bookworm packages) |
| Claude Code | 2.1.332 |
| Python | 3.12.3 |

## 4. Changes

**Policy format.** `{"version": 1, "allow": [...]}` at the plugin root. Exactly two keys, an
integer version, at most 64 unique entries of at most 128 bytes. Entries must be one of `pwd`,
`git status`, `git status --short`, or `printf <token>` with an ASCII alphanumeric or underscore
token. Any other entry invalidates the whole document.

**Resolution.** Rust: the installation root is two levels above `target/debug|release`, or the
parent of `bin/`, or the executable's own directory. SWI: the parent of `prolog/`. Both read
`<root>/policy.json` and never consult the working directory. Documented in both READMEs.

**Every decision re-reads the policy.** No cache. A missing, unreadable, malformed, oversized or
unsupported policy makes the MCP service return a JSON-RPC error; the hook converts that into
exit 2 with `LATCHGUARD: authorization unavailable.` No fallback grant exists.

**Unchanged interface.** The private stdio MCP `authorize` tool, the literal decoded-string
comparison, the 8-second adapter deadline, the 15-second host timeout with `onFailure: block`,
and `kill_on_drop(true)` are preserved. A permit is still the no-op `{}`; the code never emits
`permissionDecision: "allow"`.

**Malformed-metadata discrepancy resolved.** The Rust hook now reads the whole event, validates
it as UTF-8, then parses. Invalid UTF-8 anywhere in the event, including unused metadata, blocks
in both implementations. `compare.py` no longer carries a Rust special case.

**Denials.** The service returns the documented denial object with a reason starting
`LATCHGUARD: outside authorized scope.` and listing the configured commands (bounded to eight,
with a `(+N more)` suffix). The hook accepts a denial only in that exact shape and prefix.

**Static messages.** Both scope notices now say that only commands listed in the operator policy
are authorized, instead of naming one demonstration command.

## 5. Verification performed and results

All commands ran from the branch on this machine. Transcripts are in `d05-evidence/`.

| # | Command | Result |
|---|---|---|
| 1 | `cargo fmt --all -- --check` | pass |
| 2 | `cargo clippy --locked --workspace --all-targets -- -D warnings` | pass |
| 3 | `cargo test --locked --workspace` | 21 tests pass (7 core policy, 10 hook end-to-end, 4 MCP wire) |
| 4 | `cargo build --locked --workspace` | pass |
| 5 | `claude plugin validate .` (Rust) | pass with packaging warnings |
| 6 | `python3 tests/host_acceptance.py` (Rust) | 19/19 cases |
| 7 | `python3 tests/timeout_cleanup.py` (Rust hook) | pass |
| 8 | `python3 tests/policy_acceptance.py` (SWI) | 21/21 cases |
| 9 | `python3 tests/timeout_cleanup.py` (SWI hook) | pass |
| 10 | `python3 ../latchguard/tests/timeout_cleanup.py` (Rust hook) | pass |
| 11 | `python3 tests/compare.py ../latchguard` | 49 events x 4 pairings; all agree |
| 12 | `claude plugin validate .` (SWI) | pass with packaging warnings |
| 13 | `python3 tests/host_acceptance.py` (SWI) | 19/19 cases |

**Host cases (both implementations).** `policy`, `policy-allow-listed` (a listed `pwd` executes
and returns the working directory), `policy-missing`, `policy-version`, `policy-unsupported-entry`,
`policy-reload` (same session: permit, then deny after the policy changes), `remove`, `host-ask`,
`missing`, `missing-hook`, `disconnect`, `crash`, `error`, `timeout`, `malformed`, `unexpected`,
`empty`, `explicit-allow`, `extra-block`. In `policy`, the marker file never appeared.

**Interoperability** (`compare.py`): 49 events per pairing, identical results in
rust-rust, rust-swipl, swipl-rust and swipl-swipl. Both services advertise the same tool schema.
An invalid policy blocks identically in all four pairings. Timings, final run:

| Measurement | Rust | SWI-Prolog |
|---|---|---|
| Fresh hook median / p95 (ms, n=30) | 4.50 / 5.14 | 115.67 / 146.30 |
| Persistent RPC median / p95 (ms, n=200) | 0.396 / 0.442 | 0.286 / 0.410 |

**Red then green.** The three new suites failed against the v0.1 predicate: the Rust core test
did not compile against the old API, the hook suite failed 8 of 10, and the SWI suite denied a
listed command. Logs: `C-red-core.log`, `C-red-hook.log`, `C-red-swipl.log`.

## 6. Known limitations

1. Host results come from the real Claude CLI driven by a scripted loopback model fixture, not
   live inference and not human approval. The `host-ask` case shows host permissions still decide.
2. The policy grammar is deliberately four literal forms. It is not a shell parser and does not
   analyze arbitrary commands.
3. Denial messages disclose the configured allow list to the agent. This is deliberate: the
   agent should see its delegated authority instead of guessing. An operator who treats the
   command list as sensitive will need the disclosure level described in section 7.
4. The policy file is read on every call, which is simple and fail-closed but costs one file read
   per decision; it is not a hot path here.
5. Rust debug binaries and SWI interpreted Prolog mean absolute timings are not representative.
6. One `compare.py` run during development hit a single 12-second timeout in the
   swipl-hook/rust-service pairing; three later full runs passed with no timeout. The cause was
   not reproduced and is recorded here rather than explained away.
7. Packaging warnings remain: no LICENSE inside the plugin folders, no icon, no author metadata.
   These do not affect behavior or the validator verdict.

## 7. Decisions applied after review

- **Historical evidence is archived, not deleted.** The v0.1 host log, comparison results and
  design plan moved byte for byte to `history/v0.1/`, with a README that lists each original
  archive path and states that these are provenance, not current results. The working trees now
  hold only current code.
- **Informative denials are retained.** The denial continues to list the permitted commands.
  Operators should eventually be able to set the disclosure level; that is future work, not part
  of this milestone, and both READMEs say so.
- **Product-facing identifiers are at 0.2.0.** The Cargo workspace version (and therefore both
  crates and `Cargo.lock`), both plugin manifests, the SWI server identity and the SWI hook client
  identity all report `0.2.0`. The plugin descriptions now name the operator policy instead of one
  demonstration command.

### Still open

- Where the disclosure-level setting belongs (policy file field, plugin setting, or both) and how
  it interacts with the fail-closed rule. Not designed here.

## 8. New dependencies

None in the product. `latchguard-core` gained `serde_json` (already in the workspace lock through
`latchguard-mcp`); `Cargo.lock` was updated for that edge only. Test tooling is unchanged from
D03: Rust 1.100.0, SWI-Prolog 9.2.9, Claude Code 2.1.332, Python 3.12, all outside the repository.

## 9. Reproduce

```sh
git switch tally/v0.2-command-policy

# Rust
cd latchguard
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
cargo build --locked --workspace
claude plugin validate .
python3 tests/host_acceptance.py
python3 tests/timeout_cleanup.py

# SWI-Prolog (needs swipl 9.2.9 on PATH, plus the Rust build above)
cd ../latchguard-swipl
python3 tests/policy_acceptance.py
python3 tests/timeout_cleanup.py
python3 ../latchguard/tests/timeout_cleanup.py
python3 tests/compare.py ../latchguard
claude plugin validate .
python3 tests/host_acceptance.py
```

Toolchain setup used in D03 (`d03-evidence/reproduce.sh`) still applies.
