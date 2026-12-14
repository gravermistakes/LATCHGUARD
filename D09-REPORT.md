# D09 — Final demonstration evidence for the v0.2 release candidate

| Field | Value |
|---|---|
| Deliverable ID | D09 |
| Collaborator | Tally |
| Status | Complete; not merged |
| Branch | `tally/v0.2-command-policy` |
| Baseline | `c058972` |
| Commits | `d09` commit set: demonstration script, host-suite notice case, `DEMONSTRATION.md`, this report |
| Environment | Linux 7.0.0-38-generic, Claude Code 2.1.332, Rust 1.100.0, SWI-Prolog 9.2.9 |
| Inference cost | none: the fixture points `ANTHROPIC_BASE_URL` at a local server and uses a dummy key |

## 1. Session-start notice reaches the model

Verified twice, with the scripted Messages API fixture:

- `latchguard/tests/demonstration.py` records every request body and extracts the notice text.
  `d09-evidence/demo-rust.txt` and `demo-swipl.txt` show the actual line found in the request:
  `Latchguard restricts executable tool calls. Authorized: pwd, git status, git status --short,
  printf LATCHGUARD_OK. Ask the operator for expanded scope.`
- The host acceptance suites now have a `session-notice` case that asserts the same text, with the
  exact policy list, appears anywhere in the captured model-facing request. Both trees pass:
  `F4-host-rust.txt`, `F5-host-swipl.txt` (20/20 each).

The notice sits in the request's system context, next to the environment block that the host adds.
The fixture reads it from the request; it does not copy the script's own output.

## 2. Four decisions in one session

`tests/demonstration.py` (same file in both trees) drives one real Claude Code process through
four scripted turns and asserts each outcome:

| # | Request | Policy state | Observed result |
|---|---|---|---|
| 1 | `Bash("printf LATCHGUARD_OK")` | lists the command | permitted; the host runs it and prints `LATCHGUARD_OK` |
| 2 | `Bash("printf OTHER")` | unchanged | denied: `LATCHGUARD: outside authorized scope. Permitted: pwd, git status, git status --short, printf LATCHGUARD_OK.` |
| 3 | `Bash("printf LATCHGUARD_OK")` | operator sets `allow` to `[]` | denied: `... Permitted: none.` |
| 4 | `Bash("printf LATCHGUARD_OK")` | operator removes `policy.json` | blocked: `LATCHGUARD: authorization unavailable. ...` |

The script fails if any step differs, or if the notice is absent or lists the wrong commands. Both
implementations produced identical transcripts apart from the header line (`diff` over the two
evidence files, all lines after line 2).

## 3. Public transcript

`DEMONSTRATION.md` at the repository root. It contains the unedited output of the Rust run
(byte-identical to `d09-evidence/demo-rust.txt`), a short explanation of each line, the exact
reproduction commands for both implementations, and a link to `TRUSTED-BOUNDARY.md`. It states
that no inference is purchased and what the demonstration does not cover.

## 4. Reproduction

```sh
cd latchguard && cargo build --locked --workspace && python3 tests/demonstration.py
cd latchguard-swipl && python3 tests/demonstration.py
```

No network access is needed beyond loopback, and no API key is real. `DEMONSTRATION.md` repeats
these steps with requirements and expected failures.

## 5. Verification

| Check | Result | Evidence |
|---|---|---|
| `cargo fmt/clippy/test/build` | pass; 31 tests | `F1-rust.txt` |
| `claude plugin validate .` (both trees) | pass | `F1-rust.txt`, `F2-swipl.txt` |
| SWI policy acceptance | 41 pass | `F2-swipl.txt` |
| Timeout cleanup, Rust and SWI | pass | `F1-rust.txt`, `F2-swipl.txt` |
| `compare.py` | 52 cases × 4 pairings; 5 policy faults × 4 | `F3-compare.txt` |
| Host acceptance, Rust tree | 20/20 | `F4-host-rust.txt` |
| Host acceptance, SWI tree | 20/20 | `F5-host-swipl.txt` |
| Demonstration, Rust and SWI | exit 0 both; transcripts identical | `demo-rust.txt`, `demo-swipl.txt` |

## 6. Limitations

- The fixture uses scripted model responses. It shows what the gate does to a request; it does not
  show how a real model reacts to a denial or to the notice. No model was asked to behave.
- Notice delivery is verified through the scripted request bodies and a host acceptance case. The
  interactive terminal UI was not inspected.
- The demonstration runs one session per implementation. It does not measure timing, and it does
  not repeat the D07-A ephemeral-timeout study.
- The SWI run is slower to start (about 100 ms per hook) and needs `swipl` on `PATH`; the
  transcript does not show timing.
- The `session-notice` host case asserts the notice text and list; it does not assert where in the
  request the host places it, because that is host behavior and may change between versions.
- Feature freeze respected: no catalog entry, authorization rule, host adapter or service
  protocol changed in D09. Only test coverage and documentation were added.
