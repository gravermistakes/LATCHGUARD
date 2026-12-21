# Treehalla

Experimental branch `research/treehalla`, derived from LATCHGUARD v0.2.0 commit
`07c7ab1d9f2c9808438cd2e6fdea1ee1f2b7b528`. See [SPECIFICATION.md](SPECIFICATION.md).

This checkpoint adds native reimplementations of the Rust service in **Odin
(O0)** and **Haskell (H0)** with the same external interface as Rust: a
`latchguard-hook` binary, a private stdio `latchguard-mcp` service, a plugin
root `policy.json`, `--scope` disclosure, and the documented hook contract.
R0/R1 (Rust debug/release) and P0 (SWI-Prolog) remain unmodified controls.

## Layout

- `odin/` — O0 implementation (`core/`, `protocol/`, `hook/`, `service/`) and
  plugin files (`policy.json`, `hooks/`, `.claude-plugin/`).
- `controls/haskell/` — H0 implementation (`src/`) and plugin files.
- `tests/` — independent core-Perl conformance suite:
  `hook.t` (existing controls), `policy.t`, `protocol.t`, `differential.t`
  (all 16 hook/service pairings), `faults.t`, `lifecycle.t`, and
  `lib/Latchguard.pm` + `lib/fault_peer.pl`.
- `common/` — [authorization contract](common/authorization-contract.md) and
  [protocol contract](common/protocol-contract.md).
- `benchmarks/` — `run.pl`, `methodology.md`, raw pilot CSVs and summaries.
- `evidence/` — toolchain, test and comparison output records.
- `DECISIONS.md` — choices, deviations and observed baseline limitations.

## Build

Toolchains used here are pinned in [dependencies.lock](dependencies.lock) and
[toolchains.lock](toolchains.lock). They are installed under `.tooling/` at the
repository root (ignored by git). Reinstall them with `.tooling/setup.sh`, then
load them with `. .tooling/env.sh`. That script also sets `LIBRARY_PATH` to
`.tooling/lib` (contains a `libgmp.so` symlink to the runtime library) for GHC
linking. Production sources under `latchguard/` and `latchguard-swipl/` are not
modified.

```sh
(cd latchguard && cargo build --locked --workspace)
(cd latchguard && cargo build --locked --release --workspace)
make -C research/treehalla odin haskell
```

The first Cargo test run fetches locked dev-dependencies (for example
`fastrand v2.5.0` for `tempfile`) into the local Cargo cache. The production
dependency set is unchanged and pinned by `Cargo.lock`.

`make -C research/treehalla clean` removes only the new implementations' build
outputs (`odin/bin/`, `controls/haskell/bin/`, `controls/haskell/build/`), which
are ignored by git. `R1` is Cargo's default release profile; `O0` is built with
`odin build ... -o:speed` with bounds checks kept; `H0` is built with
`ghc -O2 -Wall`. O0 uses its native strict JSON parser and policy engine; H0
uses GHC boot libraries only with its own strict JSON/UTF-8 code.

## Verification

From the repository root (with `swipl` on `PATH` for the P0 control):

```sh
perl research/treehalla/tests/hook.t
perl research/treehalla/tests/policy.t
perl research/treehalla/tests/protocol.t
perl research/treehalla/tests/differential.t
perl research/treehalla/tests/faults.t
perl research/treehalla/tests/lifecycle.t
# Existing historical controls, unchanged:
(cd latchguard && cargo test --locked --workspace)
python3 latchguard-swipl/tests/policy_acceptance.py
python3 latchguard-swipl/tests/compare.py latchguard
```

The Rust test suite needs the locked `tempfile`/`fastrand` dev-dependency in
the Cargo cache; `--offline` is omitted because that cache is not pre-populated
in a fresh workspace.

The Perl runner installs disposable plugin trees for R0, P0, O0 and H0 and
compares exact exit status and output streams against fixed fixtures. Both new
implementations pass all six Perl suites; R0 and P0 pass all shared tests with
two untouched-baseline deviations marked `TODO` (documented in
[DECISIONS.md](DECISIONS.md)): P0 fails to format denials with more than eight
allow entries, and R0 accepts an unknown service protocol version from a faulty
peer. Existing Rust tests, SWI acceptance cases and the historical R/P
comparison also pass. See [STATUS.md](STATUS.md) and `evidence/`.

## Pilot comparison

`TREEHALLA_SAMPLES=10 perl research/treehalla/benchmarks/run.pl` measured cold
hook calls for permit, deny and unavailable workloads (30 observations each):

| Config | Permit median ms | Deny median ms | Unavailable median ms |
|---|---:|---:|---:|
| O0 (Odin) | 2.05 | 1.86 | 1.23 |
| H0 (Haskell) | 2.79 | 2.99 | 1.78 |
| R1 (Rust release) | 2.92 | 2.68 | 1.53 |
| R0 (Rust debug) | 3.98 | 4.18 | 1.77 |
| P0 (SWI-Prolog) | 90.72 | 90.88 | 42.44 |

These are pilot samples below the specification's minimum sample count; see
[methodology.md](benchmarks/methodology.md) and raw
`benchmarks/results/pilot-o0-h0.csv`. They do not justify an architecture
recommendation.

## Limits

R2, T1, T2, X1, X2 and R3 are not implemented. Trealla v4.1.9 `tpl` builds
standalone and runs, but engine integration (T1/T2) was not implemented; XSB
was not installed. No sanitizer, fuzz, RSS, allocation or full-campaign
benchmark work was done. No host acceptance or production migration claim is
made.
