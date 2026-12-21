# Experimental status (checkpoint 2026-12-21)

## Configuration register

| ID | Description | Status |
|---|---|---|
| R0 | Existing Rust, Cargo debug build | Passing controls; unchanged |
| R1 | Existing Rust, Cargo release build | Built and benchmarked; unchanged |
| P0 | Existing SWI-Prolog 9.2.9 | Passing controls; unchanged (baseline deviations below) |
| O0 | Native Odin (`odin -o:speed`), strict JSON, native policy engine | Implemented and passing |
| H0 | Native Haskell (`ghc -O2 -Wall`), strict JSON, native policy engine | Implemented and passing |
| R2 | Minimal Rust, lightweight architecture | Not implemented |
| T1 | Odin + Trealla isolated process | Not implemented (Trealla `tpl` built standalone) |
| T2 | Odin + Trealla embedded | Not implemented |
| X1 | Odin + XSB isolated process | Not implemented (XSB not installed) |
| X2 | Odin + XSB embedded | Not implemented |
| R3 | Rust + Trealla embedded | Not implemented |

## Toolchains established

Rust 1.100.0 (rustc/cargo), GHC 9.12.5, Odin `dev-2026-12` nightly `709b1cf`,
clang 18.1.3 linker driver, SWI-Prolog 9.2.9 and Trealla v4.1.9 (standalone
`tpl`). All are installed under `.tooling/` at the repository root (ignored by
git; `.tooling/setup.sh` reinstalls them; wrappers in `.tooling/bin` linked from
`~/.local/bin`); sources, versions and checksums are in `dependencies.lock` and
`toolchains.lock`. XSB was not installed.

## Verification observed

- Existing Rust native tests: pass (31 tests; log in `evidence/rust-tests-final.txt`).
- Existing SWI-Prolog policy acceptance (Python, unchanged): 39 PASS (log in
  `evidence/swipl-acceptance.txt`).
- Existing R/P comparison (Python, unchanged): four hook/service pairings pass
  52 hook cases and five policy faults each; median R0 4.04 ms vs P0 107.1 ms
  from the earlier run in `evidence/comparison.json`.
- Independent Perl suite (core modules only, expected values fixed from the
  canonical contract):
  - `hook.t`: 18 assertions pass for R0 and P0.
  - `policy.t`: 123 assertions per configuration; R0, O0, H0 pass. P0 passes
    122 with one `TODO` expected failure for its baseline >8-entry denial defect.
  - `protocol.t`: passes for R0, P0, O0, H0 (initialize/version negotiation,
    tools/list schema, permit/deny payloads, malformed arguments, error codes,
    invalid policies, reload, malformed/pre-init frames, 2 MiB RPC bound for
    O0/H0).
  - `differential.t`: all 16 hook/service pairings pass 68 cases each (shared
    contract cases + five invalid-policy faults); O0/H0 strictness and
    adversarial-input checks pass (30,000 unique keys and a 100,000-digit
    unused integer finish well inside the host deadline).
  - `faults.t`: all four configurations fail closed under 25 faulty-peer modes
    plus missing/non-executable service (33 assertions for R0, 36 for O0/H0
    and 36 for P0); a `structuredContent: null` reply is rejected as unavailable
    by R0/O0/H0 (P0 accepts it; documented baseline difference); O0/H0 accept
    response lines up to 262,144 bytes and reject 262,145 bytes; timeout exits
    within bounds and leaves no running peer. R0 has one `TODO` expected failure
    for accepting an unknown service protocol version; P0 missing-`swipl`
    launcher exits 127 instead of 2 (never permits) and is documented.
  - `lifecycle.t`: repeated calls, atomic policy rename revocation, four-decision
    persistent session, interleaved roots, eight concurrent hooks and no leaked
    service processes pass for all four configurations.

Raw TAP files are in `evidence/perl-*.tap`.

## Benchmark pilot

`TREEHALLA_SAMPLES=10` (30 observations per configuration/workload) in
`benchmarks/results/pilot-o0-h0.csv` and
`benchmarks/results/summary-pilot-o0-h0.csv`; medians in ms:

| Config | Permit | Deny | Unavailable |
|---|---:|---:|---:|
| O0 | 2.054 | 1.857 | 1.230 |
| H0 | 2.794 | 2.994 | 1.783 |
| R1 | 2.919 | 2.680 | 1.527 |
| R0 | 3.977 | 4.176 | 1.772 |
| P0 | 90.723 | 90.882 | 42.437 |

Pilot only; below the required sample counts. No throughput, RSS, allocation,
sanitizer, fuzz or compilation-time measurements were made.

## Known baseline deviations (production code not modified)

- P0 cannot format a denial with more than eight allow entries
  (`policy:scope_message/2` calls unimported `append/3`), so it reports
  unavailable; R0/O0/H0 quote the first eight and `(+N more)`.
- R0's rmcp client accepts an unknown service `protocolVersion`; P0/O0/H0
  reject it.
- P0's shell launcher exits 127 with a shell error when `swipl` is absent
  (never permits); canonical hook failure is exit 2 with `UNAVAILABLE`.
- P0 emits slightly different whitespace in its denial JSON text; parsed JSON
  is identical.
- P0's hook accepts `structuredContent: null` as absent; R0/O0/H0 reject any
  `structuredContent` field, including null.
- O0/H0 reject duplicate object keys at all depths and JSON nesting over 128
  levels, stricter than R0; tested and documented in `DECISIONS.md`.

## Remaining work

TH03–TH05 (Trealla/XSB integrations, R2/R3, full verification coverage such as
mutation controls and allocation-exhaustion tests, sanitizer/fuzz diagnostics,
full 1,000/10,000-sample benchmarks, persistent-service and memory measurements,
comparative architecture report, Python retirement/archival) remain open. No
production migration or host acceptance claim is made.
