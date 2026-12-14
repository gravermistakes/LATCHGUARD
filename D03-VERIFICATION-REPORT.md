# LATCHGUARD — D03 Reproducibility Report

**Deliverable ID:** D03
**Collaborator:** Tally
**Status:** **COMPLETE**

All baseline tests that the archives document were executed in this environment and passed.
No source file was modified. Archived results were not reused: every result below comes from a
run on this machine on 2026-12-14.

---

## 1. Artifacts

| Artifact | Path |
|---|---|
| This report | `D03-VERIFICATION-REPORT.md` |
| Evidence log bundle | `d03-evidence/` (10 logs, see §5) |
| Exact rerun script | `d03-evidence/reproduce.sh` |
| Scratch extraction (disposable) | `d03-work/large/`, `d03-work/small/` |

## 2. Inputs and versions used

| Input | Size (bytes) | SHA-256 (computed here) |
|---|---|---|
| `latchguard-v0.1-rust-swipl-handoff.zip` (authoritative implementation baseline) | 3,655,279 | `707f3793e4f0e21791e613fb0a6211cdb13044c062b8192c8809a5cb2372839e` |
| `LATCHGUARD-FREEBUFF-HANDOFF.zip` (historical spec + brand assets) | 239,043 | `4fa82a0c6d6bc2a3ea12fc57158df6463daf9497fe316e38910e8b242e2791d6` |

`sha256sum -c SHA256SUMS.txt` in the larger archive: **37 of 37 files OK**
(`d03-evidence/04-sha256sum-check.txt`). This matches the checksum count Rook verified.

Environment inventory:

| Component | Version / value |
|---|---|
| OS | Ubuntu 24.04.5 LTS, Linux 7.0.0-38-generic, x86_64 |
| glibc | 2.39 (archive reference machine: 2.41) |
| Python | 3.12.3 |
| Node / npm | v24.22.1 / 11.19.1 |
| Rust / Cargo | 1.100.0 / 1.100.0 (matches archive reference) |
| SWI-Prolog | 9.2.9 (matches archive reference) |
| Claude Code | 2.1.332 (matches archive reference) |
| CPUs | 2 |

Runtimes that were absent at start: `rustc`, `cargo`, `swipl`, `scryer-prolog`, `claude`.
`scryer-prolog` remains absent; it is the future target, not part of v0.1.

## 3. Changes made

**Source: none.** `diff -r` between each extracted tree and its working copy is empty
(build output under `target/` excluded). No archive member was edited, and the zip files
are unchanged.

**Added only:**
- `D03-VERIFICATION-REPORT.md` (this file)
- `d03-evidence/` (logs, compare output, rerun script)
- `d03-work/` (scratch extraction used for the runs; safe to delete)

Files supplied by the larger archive stay in `d03-work/large/`. The Prolog comparison script
expects the Rust tree at `../latchguard`, so the extraction keeps that relative path. A second
copy at `/tmp/d03/run/` was used for the runs, so the original trees stayed pristine.

## 4. Verification performed

Two disposable working copies were used (`/tmp/d03/run/rust`, `/tmp/d03/run/swipl`), plus the
untouched extracted tree for the shipped-binary run. Every documented baseline command was run
there, in this order:

| # | Command | Result |
|---|---|---|
| 1 | `sha256sum -c SHA256SUMS.txt` | PASS, 37/37 |
| 2 | `cargo fmt --all -- --check` | PASS, exit 0 |
| 3 | `cargo clippy --locked --workspace --all-targets -- -D warnings` | PASS, exit 0 |
| 4 | `cargo test --locked --workspace` | PASS, 3 tests (1 policy, 2 stdio contract) |
| 5 | `cargo build --locked --workspace` | PASS, 36.19 s |
| 6 | `claude plugin validate .` (Rust tree) | PASS with warnings, exit 0 |
| 7 | `python3 tests/host_acceptance.py` (Rust, rebuilt binaries) | PASS, 14/14 cases |
| 8 | `python3 tests/host_acceptance.py` (Rust, archive's shipped binaries) | PASS, 14/14 cases |
| 9 | `python3 tests/host_acceptance.py` (SWI-Prolog tree) | PASS, 14/14 cases |
| 10 | `python3 tests/timeout_cleanup.py` (Rust hook) | PASS |
| 11 | `python3 tests/timeout_cleanup.py` (SWI hook) | PASS |
| 12 | `python3 tests/compare.py ../rust` (SWI tree) | PASS, 144/144 hook events, identical tool schemas |
| 13 | `claude plugin validate .` (SWI tree) | PASS with warnings, exit 0 |

### Observed details

**Rust unit and wire tests.** `only_exact_request_passes` covers 11 tool/command pairs and
accepts only `Bash` + `printf LATCHGUARD_OK`. `stdio_authorization_contract` checks the advertised
`authorize` tool, 8 request shapes, the unknown-tool error and an empty temp directory after
shutdown. `malformed_frame_cannot_return_tool_success` passes.

**Rust host acceptance (rebuilt and shipped binaries).** The real Claude Code 2.1.332 CLI ran
against the scripted loopback Messages API fixture. All 14 cases passed both times:
`policy, remove, host-ask, missing, missing-hook, disconnect, crash, error, timeout, malformed,
unexpected, empty, explicit-allow, extra-block`. In `policy`, the exact command returned
`LATCHGUARD_OK`, the other four requests were denied with the scope reason, and no `forbidden`
marker existed afterwards. In `remove`, the second identical request in the same session was denied
as unavailable.

**SWI-Prolog host acceptance.** Same 14 cases, all passed. This required one environment fix
(see §7): Claude Code passes a reduced environment to hooks, so `LD_LIBRARY_PATH` does not reach
`swipl`. A launcher script on `PATH` supplies it. No archive file was changed.

**Timeout cleanup.** Both hooks denied a stalled service with exit code 2 and left no running
child 200 ms after exit. This reproduces the `kill_on_drop(true)` fix on the Rust side.

**Interoperability and timing** (`d03-evidence/compare.json`), this machine:

| Measurement | Rust | SWI-Prolog |
|---|---|---|
| Hook events, all four hook/service pairings | 36/36 each | 36/36 each |
| Fresh-hook median / p95 (ms, n=30) | 4.32 / 4.73 | 94.69 / 106.18 |
| Persistent RPC median / p95 (ms, n=200) | 0.298 / 0.321 | 0.199 / 0.224 |

The archived run reported 4.71/5.73 ms fresh-hook Rust and 113.20/132.21 ms fresh-hook SWI.
Absolute times differ because the machine differs; the ~20x fresh-process ratio and the ordering
of the two implementations agree with the archive. Both services advertised identical tool
definitions, and the asymmetric case in the archive is reproduced: for an invalid UTF-8 byte in
an unused top-level metadata value, the Rust hook permits and the SWI hook blocks. `compare.py`
encodes that expectation and it held for all four pairings.

## 5. Evidence files

| File | Content |
|---|---|
| `d03-evidence/04-sha256sum-check.txt` | All 37 checksum lines |
| `d03-evidence/rust-build.log` | Locked workspace build |
| `d03-evidence/rust-test.log` | `cargo test --locked --workspace` |
| `d03-evidence/rust-host.log` | 14/14 host cases, rebuilt binaries |
| `d03-evidence/rust-shipped-host.log` | 14/14 host cases, archive binaries |
| `d03-evidence/swipl-host.log` | 14/14 host cases, SWI-Prolog |
| `d03-evidence/compare.json`, `compare.err` | Interoperability and timing report |
| `d03-evidence/claude-install.log`, `swipl-validate.log` | Tooling and plugin validation |
| `d03-evidence/reproduce.sh` | Exact rerun procedure |

## 6. Known limitations

1. **Host authenticity.** `host_acceptance.py` drives the real CLI, but model replies come from a
   local scripted fixture with a dummy API key. Live inference, interactive approval prompts and
   human review were not exercised. The `host-ask` case shows that host permissions still decide,
   with no approval surface.
2. **One machine, one run.** The suite ran once per implementation. Timing figures are single-run
   medians on 2 CPUs, not a benchmark.
3. **Platform drift.** Reference results were taken on glibc 2.41 / kernel 6.18; this host is
   glibc 2.39 / kernel 7.0. The Rust shipped binaries are not portable releases, though they did
   run here.
4. **SWI install shape.** SWI-Prolog came from unpacked Debian bookworm packages (`+b1` build),
   not a system install, and is reached through a launcher that sets `LD_LIBRARY_PATH`. Version
   matches 9.2.9, but the install path differs from the archive machine.
5. **Scope.** v0.1 authority is exactly `Bash("printf LATCHGUARD_OK")`. Nothing here proves a
   configurable command allowlist, shell-construct filtering or OS-level containment.
6. **Not executed:** Scryer Prolog (absent, future target); the v0.2 Bash authorization milestone
   (out of D03 scope); other OSes; other Claude Code versions; the original Debian environment.
7. **Plugin validation.** Both trees pass `claude plugin validate` with warnings: the plugin
   directory profile also flags a missing LICENSE and a missing icon. Those are packaging gaps,
   not test failures.

## 7. Unresolved items and issues found

- **Decision for Anja/Rook:** per the order, the older file-capability v0.2 spec in
  `LATCHGUARD-FREEBUFF-HANDOFF.zip` is treated as superseded by the consolidated archive's Bash
  authorization milestone. No v0.2 work was attempted.
- **Environment issue, worked around:** the SWI host suite fails as documented if `swipl` cannot
  find `libtcmalloc_minimal.so.4` in the hook's environment, because Claude Code builds a reduced
  env. Anyone reproducing this needs either a system SWI install or a launcher on `PATH`.
- **Version selection:** the Debian `9.2.9+dfsg-1.2` build needs GLIBC_2.43 and will not start on
  glibc 2.39. The `9.2.9+dfsg-1+b1` build (glibc 2.36) does. This is worth writing down for future
  reproduction attempts.
- **Open question for Anja/Rook:** whether `d03-work/` (the extracted archives, ~12 MB, including
  the debug binaries) should stay in the repository or be removed after review.

## 8. New dependencies

Installed for this task only, all outside the repository:

| Dependency | Source | Location |
|---|---|---|
| Rust 1.100.0 + clippy + rustfmt | `sh.rustup.rs`, minimal profile | `/tmp/d03/cargo`, `/tmp/d03/rustup` |
| SWI-Prolog 9.2.9 | Debian bookworm `.deb` (core, core-packages, nox) | `/tmp/d03/swipl-root-b1` |
| `libtcmalloc-minimal4` 2.10 | Debian bookworm `.deb` | `/tmp/d03/swipl-root-b1` |
| Claude Code 2.1.332 | npm registry | `/tmp/d03/npm` |
| `swipl` launcher | created locally | `/tmp/d03/bin/swipl` |

These live in `/tmp` and do not survive a new sandbox. `d03-evidence/reproduce.sh` rebuilds them.

## 9. Reproduction procedure (executed here)

```sh
unzip -q latchguard-v0.1-rust-swipl-handoff.zip -d work && cd work
sha256sum -c SHA256SUMS.txt                     # expects 37 OK

# Toolchain (versions from the archive README)
curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain 1.100.0
rustup component add clippy rustfmt
npm install --prefix /tmp/npm @anthropic-ai/claude-code@2.1.332
export PATH=/tmp/npm/node_modules/.bin:$HOME/.cargo/bin:$PATH

# Rust baseline
cd latchguard
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
cargo build --locked --workspace
claude plugin validate .
python3 tests/host_acceptance.py                 # 14 PASS lines
python3 tests/timeout_cleanup.py                 # PASS timeout cleanup

# SWI-Prolog comparison (needs swipl 9.2.9 on PATH)
cd ../latchguard-swipl
python3 tests/timeout_cleanup.py
python3 ../latchguard/tests/timeout_cleanup.py
python3 tests/compare.py ../latchguard
claude plugin validate .
python3 tests/host_acceptance.py                 # 14 PASS lines
```

Use a throwaway copy for the cargo build if the extracted tree must stay byte-exact.
