# Treehalla

Experimental branch `research/treehalla`, derived from LATCHGUARD v0.2.0 commit
`07c7ab1d9f2c9808438cd2e6fdea1ee1f2b7b528`. See [SPECIFICATION.md](SPECIFICATION.md).

This checkpoint implements native and engine-backed configurations with the
same external interface as Rust: a `latchguard-hook` binary, a private stdio
`latchguard-mcp` service, a plugin root `policy.json`, `--scope` disclosure,
and the documented hook contract. R0/R1 (Rust debug/release) and P0
(SWI-Prolog) remain unmodified controls.

## Configurations

| ID | Stack | Engine | Integration |
|---|---|---|---|
| R0/R1 | Existing Rust (debug/release) | Native Rust | Production architecture (controls) |
| R2 | Minimal Rust, std only | Native Rust | Matched lightweight architecture |
| R3 | Minimal Rust | Trealla v4.1.9 | Embedded `libtrealla.a` |
| P0 | Existing SWI-Prolog 9.2.9 | SWI-Prolog | Production architecture (control) |
| O0 | Odin `-o:speed` | Native Odin | Matched lightweight architecture |
| H0 | GHC 9.12.5 `-O2 -Wall` | Native Haskell | Matched lightweight architecture |
| T1 | Odin | Trealla v4.1.9 | Isolated `tpl` process |
| T2 | Odin | Trealla v4.1.9 | Embedded `libtrealla.a` |
| X1 | Odin | XSB 5.1.0 | Isolated `xsb` process |
| X2 | Odin | XSB 5.1.0 | Embedded `libxsb.so` via C shim |
| D0 | Odin | Souffle 2.5 Datalog | Isolated `souffle` process |

## Layout

- `odin/` — O0 implementation (`core/`, `protocol/`, `hook/`, `service/`) and
  plugin files; `odin/engines/` — T1/T2/X1/X2/D0 services.
- `controls/haskell/` — H0 implementation and plugin files.
- `controls/rust-min/` — R2 minimal std-only Rust implementation.
- `controls/rust-trealla/` — R3 minimal Rust with embedded Trealla.
- `configs/<ID>/` — engine trusted policy programs (`prolog/policy.pl` or
  `datalog/policy.dl`), build scripts/README and example `policy.json`.
- `tests/` — independent core-Perl conformance suite:
  `hook.t` (existing controls), `policy.t`, `protocol.t`, `differential.t`
  (base pairings plus new configurations and strictness checks), `faults.t`,
  `lifecycle.t`, and `lib/Latchguard.pm` + `lib/fault_peer.pl`.
- `common/` — [authorization contract](common/authorization-contract.md) and
  [protocol contract](common/protocol-contract.md).
- `benchmarks/` — `run.pl`, `persistent.pl`, `memory.pl`, `summarize.pl`,
  `methodology.md`, raw CSVs and summaries.
- `evidence/` — toolchain, test, build-time, footprint and comparison records.
- `DECISIONS.md` — choices, deviations and baseline limitations.
- `COMPARISON.md` — comparative evaluation and recommendation.

## Build

Toolchains are pinned in [dependencies.lock](dependencies.lock) and
[toolchains.lock](toolchains.lock). They are installed under `.tooling/` at the
repository root (ignored by git). Reinstall them with `.tooling/setup.sh`, then
load them with `. .tooling/env.sh`. That script also sets `LIBRARY_PATH` to
`.tooling/lib` (contains `libgmp.so` and `libtrealla.a` symlinks) and PATH
includes wrappers for `tpl`, `xsb` and `souffle`. Production sources under
`latchguard/` and `latchguard-swipl/` are not modified.

```sh
(cd latchguard && cargo build --locked --workspace)
(cd latchguard && cargo build --locked --release --workspace)
make -C research/treehalla all
```

`make -C research/treehalla all` builds all new configurations (`odin`,
`haskell`, `R2`, `R3`, `T1`, `T2`, `X1`, `X2`, `D0`) and the existing Rust
controls. `make -C research/treehalla clean` removes only new build outputs.
O0 uses its native strict JSON parser and policy engine; H0 uses GHC boot
libraries only; R2/R3 use std-only Rust; engine configurations validate policy
in Odin or Rust and delegate only the exact-match decision to the trusted
engine program. Build outputs are ignored by git.

## Verification

From the repository root (with `. .tooling/env.sh` loaded):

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

`TREEHALLA_IMPLS=R2,R3` restricts a suite to selected implementations. The
Perl runner installs disposable plugin trees for each configuration and
compares exact exit status and output streams against fixed fixtures. All six
suites pass for every configuration in the harness (R0, P0, O0, H0, R2, R3,
T1, T2, X1, X2, D0); R0 and P0 retain two untouched-baseline TODO
expectations documented in [DECISIONS.md](DECISIONS.md). R1 shares the R0
production source and is built and benchmarked.
Raw TAP files are in `evidence/perl-*.tap`. The Rust test suite needs the
locked `tempfile`/`fastrand` dev-dependency in the Cargo cache; `--offline` is
omitted because that cache is not pre-populated in a fresh workspace.

## Benchmarks and comparison

`benchmarks/results/cold-all.csv` (3 batches × 50 samples, 150 observations per
configuration and workload), `persistent-all.csv` (200 observations per
workload), `memory-all.csv` and summaries are checked in. These samples are
below the specification minimum counts and are reported as a checkpoint
comparison. The measured comparison and recommendation are in
[COMPARISON.md](COMPARISON.md); key cold-hook medians (ms):

| Config | Permit | Deny | Unavailable |
|---|---:|---:|---:|
| R2 | 3.41 | 3.40 | 2.46 |
| O0 | 3.74 | 3.56 | 2.38 |
| R1 | 4.84 | 5.56 | 2.94 |
| H0 | 5.43 | 5.93 | 3.47 |
| R0 | 7.59 | 7.92 | 3.13 |
| D0 | 20.29 | 20.72 | 2.48 |
| X2 | 31.59 | 31.84 | 2.63 |
| R3 | 36.92 | 36.20 | 2.61 |
| T2 | 39.27 | 41.80 | 2.71 |
| T1 | 44.90 | 41.08 | 2.66 |
| X1 | 97.01 | 100.38 | 2.60 |
| P0 | 192.71 | 179.69 | 77.77 |

## Limits

No sanitizer, fuzz, mutation-control, allocation-exhaustion, compilation-time
for R0/R1, or full-campaign benchmark work was done. Embedded engine calls rely
on the hook's eight-second deadline for timeout. No host Tier I acceptance or
production migration claim is made.
