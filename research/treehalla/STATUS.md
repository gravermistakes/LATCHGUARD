# Experimental status (checkpoint 2026-12-21)

## Configuration register

| ID | Description | Status |
|---|---|---|
| R0 | Existing Rust, Cargo debug build | Passing controls; unchanged |
| R1 | Existing Rust, Cargo release build | Built and benchmarked; unchanged |
| P0 | Existing SWI-Prolog 9.2.9 | Passing controls; unchanged (baseline deviations below) |
| R2 | Minimal Rust (std only), lightweight architecture, native policy | Implemented and passing |
| R3 | Minimal Rust + embedded Trealla | Implemented and passing |
| O0 | Native Odin (`odin -o:speed`), strict JSON, native policy engine | Implemented and passing (audit fixes applied) |
| H0 | Native Haskell (`ghc -O2 -Wall`), strict JSON, native policy engine | Implemented and passing (audit fixes applied) |
| T1 | Odin + Trealla isolated `tpl` process | Implemented and passing |
| T2 | Odin + Trealla embedded (`libtrealla.a`) | Implemented and passing |
| X1 | Odin + XSB isolated `xsb` process | Implemented and passing |
| X2 | Odin + XSB embedded (`libxsb.so` via minimal C shim) | Implemented and passing |
| D0 | Odin + Souffle Datalog isolated process | Implemented and passing |

## Toolchains established

Rust 1.100.0 (rustc/cargo), GHC 9.12.5, Odin `dev-2026-12` nightly `709b1cf`,
clang 18.1.3, SWI-Prolog 9.2.9, Trealla v4.1.9 (`tpl` and `libtrealla.a`),
XSB 5.1.0 Green Tea (`xsb` and `libxsb.so`) and Souffle 2.5 (interpreter plus
`libncurses6`) are installed under `.tooling/` at the repository root (ignored
by git; `.tooling/setup.sh` reinstalls with stages `rust ghc odin clang swipl
trealla xsb souffle wrappers`). Wrappers in `.tooling/bin` are linked from
`~/.local/bin`; sources, versions and checksums are in `dependencies.lock` and
`toolchains.lock`. XSB's unused Python/Janus bridge was not configured by its
build.

## Verification observed

All six Perl suites pass for all configured implementations:

- `hook.t`: 18 assertions for R0 and P0.
- `policy.t`: 123 assertions per configuration (11 configurations); P0 has one
  `TODO` expected failure for its baseline >8-entry denial defect.
- `protocol.t`: 202 assertions per configuration.
- `lifecycle.t`: 29 assertions per configuration.
- `differential.t`: 46 top-level subtests — all 16 pairings of the four base
  implementations, each new configuration paired with the shared O0 hook and
  service, and strictness/boundary checks (duplicate keys at depth, 127/128
  nesting boundary, 30,000-key and 100,000-digit events).
- `faults.t`: 25 faulty-peer modes, timeout cleanup, 2 MiB RPC bound, 256 KiB
  response bound, invalid-UTF-8 replies, structured-content rejection, and
  missing/non-executable service checks; P0/R0 baseline deviations are asserted
  as documented.

Raw TAP files are in `evidence/perl-*.tap`. `make -C research/treehalla all`
rebuilds every new implementation; clean build times are in
`evidence/build-times.txt` (Odin ~10.7 s, H0 ~2.6 s, R2 ~1.0 s, R3 ~0.9 s,
each engine target ~11 s). Existing Rust, SWI-Prolog acceptance and historical
comparison evidence were preserved.

### Independent audit fixes

An audit of O0/H0 found and the checkpoint fixed: O0 now validates UTF-8 in
every JSON parse (including service replies and denial bodies), no longer frees
returned parser array/object storage, and opens policy files with non-blocking
flags; H0 bounded readers now consume at most limit+1 bytes, output failures
use the canonical fail-closed path, and handles/children are cleaned up on
exceptions. `faults.t` adds invalid-UTF-8 reply modes and `differential.t` pins
the 127/128 nesting boundary.

## Benchmark checkpoint

Cold-hook: 3 batches × 50 samples (150 observations per cell);
persistent: 200 observations per cell; RSS: idle/peak persistent service
process; host and toolchains in `evidence/`. These are below the
specification's minimum sample counts. Median milliseconds:

| Config | Cold permit | Cold deny | Persistent permit | Persistent deny | Idle RSS kB |
|---|---:|---:|---:|---:|---:|
| R2 | 3.408 | 3.401 | 0.109 | 0.240 | 2,156 |
| O0 | 3.739 | 3.560 | 0.218 | 0.427 | 2,036 |
| R1 | 4.843 | 5.556 | 0.192 | 0.328 | 4,628 |
| H0 | 5.425 | 5.931 | 0.291 | 0.409 | 4,124 |
| R0 | 7.592 | 7.924 | 0.467 | 0.644 | 6,964 |
| D0 | 20.292 | 20.718 | 12.871 | 12.992 | 2,148 |
| X2 | 31.593 | 31.836 | 0.225 | 0.330 | 15,452 |
| R3 | 36.918 | 36.196 | 0.127 | 0.304 | 8,852 |
| T2 | 39.270 | 41.802 | 0.147 | 0.261 | 9,068 |
| T1 | 44.897 | 41.083 | 33.244 | 29.684 | 2,116 |
| X1 | 97.011 | 100.376 | 73.304 | 79.045 | 2,128 |
| P0 | 192.706 | 179.691 | 0.387 | 0.592 | 8,476 |

Raw data and summaries are in `benchmarks/results/`; the full comparison,
footprint, build-time and recommendation are in [COMPARISON.md](COMPARISON.md).
Primary recommendation for the current policy: O0 (Odin native), with R2
(minimal Rust native) as the strongest alternative; T2 if an embedded Prolog
engine is needed.

## Known baseline deviations (production code not modified)

- P0 cannot format a denial with more than eight allow entries
  (`policy:scope_message/2` calls unimported `append/3`), so it reports
  unavailable; all other implementations quote the first eight and `(+N more)`.
- R0's rmcp client accepts an unknown service `protocolVersion`; P0, O0, H0 and
  all new configurations reject it.
- P0's shell launcher exits 127 with a shell error when `swipl` is absent
  (never permits); canonical hook failure is exit 2 with `UNAVAILABLE`.
- P0 emits slightly different whitespace in its denial JSON text; parsed JSON
  is identical.
- P0's hook accepts `structuredContent: null` as absent; strict implementations
  reject any `structuredContent` field, including null.
- O0/H0/new implementations reject duplicate object keys at all depths and JSON
  nesting over 128 containers, stricter than R0; tested and documented.
- P0 showed intermittent hook timeouts under heavy repeated runs (one fault
  run and one differential run, both involving P0 hook plus another service);
  the same cases passed on retry and in isolated loops. The production P0 hook
  is unmodified.

## Remaining work

Full 1,000/10,000-sample benchmark campaign, sanitizer/fuzz diagnostics,
allocation-exhaustion tests, mutation-control fixtures, RSS of isolated engine
children, compilation-time comparison of R0/R1, code deduplication across
Odin/Rust service copies, host Tier I acceptance integration, Python
verification retirement/archival and production migration remain open. No
production migration or host acceptance claim is made.
