# Decisions and deviations

This file records implementation choices, environmental constraints and
deviations from `SPECIFICATION.md` for this checkpoint. Production code under
`latchguard/` and `latchguard-swipl/` was not modified.

## Scope delivered in this checkpoint

- Toolchains installed user-space (no root/sudo; `no-new-privileges` prevents
  package installation): Rust 1.100.0, GHC 9.12.5, Odin `dev-2026-12` nightly
  `709b1cf`, SWI-Prolog 9.2.9 and clang 18.1.3 under `.tooling/` at the
  repository root, with wrappers in `.tooling/bin` (linked from `~/.local/bin`)
  and `.tooling/env.sh`. The installation is reproduced by `.tooling/setup.sh`.
  Trealla v4.1.9 source was cloned and its standalone interpreter `tpl` built.
  XSB was not installed.
- Controls reproduced: R0 (Cargo debug), R1 (Cargo release) and P0 (SWI-Prolog).
- New implementations: O0 (native Odin) and H0 (native Haskell), both with the
  matched lightweight architecture: one `latchguard-hook` binary and one
  `latchguard-mcp` binary, plugin root policy, `--scope`, private stdio MCP and
  identical external hook contract.
- Independent verification written in core Perl only (`tests/hook.t`,
  `policy.t`, `protocol.t`, `differential.t`, `faults.t`, `lifecycle.t`, plus
  `tests/lib/Latchguard.pm` and `tests/lib/fault_peer.pl`). No new Python
  implementation or test code was added. Existing Rust, SWI-Prolog, Python
  comparison fixtures and historical evidence were preserved.
- Cold-hook pilot benchmark extended with O0 and H0.

Not implemented in this checkpoint (pending later Treehalla milestones):
R2, T1, T2, X1, X2, R3, sanitizer/fuzz diagnostics, full sample-count benchmark
campaign, RSS/allocation measurements, mutation-control fixtures, Python
verification retirement/archival, and host Tier I acceptance integration.
Trealla `tpl` builds and runs standalone, but engine integration (T1/T2) was not
implemented. XSB source retrieval was not attempted beyond checking the Ubuntu
package index (absent).

## Toolchain environment decisions

- Toolchains are installed under `.tooling/` at the repository root, which is
  ignored by git; `.tooling/setup.sh` is committed and reinstalls the pinned
  versions. Sources, versions and checksums are recorded in
  `dependencies.lock` and `toolchains.lock`. Reproduction requires running
  `.tooling/setup.sh` (or providing equivalent versions on `PATH`).
- GHC bindist documentation and profiling libraries were removed after
  installation to save disk space (H0 uses neither).
  Linking on this container needs `LIBRARY_PATH=.tooling/lib` (set by
  `.tooling/env.sh`) because only the runtime `libgmp.so.10` is present and
  `.tooling/lib/libgmp.so` is a symlink to it. A standard GHC installation uses
  the system `libgmp` development package.
- Odin uses the extracted clang 18.1.3 as linker driver. Both new
  implementations keep runtime bounds checks enabled (Odin default, GHC `-O2`).
- The Rust launcher wrappers in `.tooling/bin` use `#!/bin/bash`
  because `/bin/sh` (dash) drops environment variables with hyphens such as
  `CARGO_BIN_EXE_latchguard-hook`, which the pinned Rust integration tests read
  with `env!`. With bash wrappers, all 31 native Rust tests pass unchanged.
- The Odin and Haskell binaries are not committed; build outputs are ignored by
  `research/treehalla/.gitignore` and reproduced with `make`.

## Implementation decisions

- **Odin JSON:** `core:encoding/json` typed decoding is not assumed equivalent
  to the strict policy parser. O0 uses a small strict RFC 8259 parser in
  `odin/core/core.odin`: strict UTF-8 validation, duplicate object keys rejected
  at every depth, integer lexeme parsing for `version` (`i64`), 128-level
  nesting bound, no float coercion, trailing data rejected, request-scoped temp
  allocator. Only Odin's core library is used (no third-party packages).
- **Haskell JSON:** H0 uses GHC boot libraries only (base, bytestring,
  containers, unix, process, filepath) and a strict JSON parser/UTF-8 codec in
  `src/Json.hs` and `src/Utf8.hs`; no aeson or other external dependency. GHC
  `-Wall` is clean; binaries are 1.7 MB and 1.6 MB. Object duplicate checks use
  a `Data.Set` and array/object construction uses reverse accumulators; integer
  lexemes longer than 19 digits keep their raw form without an `Integer`
  conversion, so large unused numbers cannot stall parsing.
- **Odin JSON duplicate checks:** the strict parser uses a built-in
  `map[string]bool` for O(n) duplicate-key detection, so a large valid object
  with many unique keys cannot cause quadratic parsing time.
- **Policy loading:** Both new implementations resolve the installation root
  from the executable path (`bin/` -> parent, `target/debug|release` -> parent's
  parent, otherwise executable directory), check regular files with descriptor
  `fstat`, read at most 65,537 bytes, validate UTF-8 and re-read the policy on
  every decision. `--scope` prints the notice or `UNAVAILABLE` with exit 0.
- **Hook/service architecture:** The hook spawns the sibling service binary,
  performs the four-step stdio exchange (`initialize`, initialized
  notification, `tools/call`), validates response id, version, shape and
  verdict, and uses a monotonic eight-second deadline. On timeout the child is
  killed and reaped. Neither binary opens a listener or runs shell commands.
- **Odin bounds:** Keep Odin bounds checks in all builds. Add an explicit
  2 MiB service request-line bound and 256 KiB hook response-line bound
  (262,144 bytes excluding the newline accepted; 262,145 rejected).
- **Haskell bounds:** Add a 2 MiB request-line bound, 256 KiB hook
  response-line bound (same exact-boundary semantics as O0) and a 128-level
  JSON nesting bound. These are documented and tested in `protocol.t`,
  `policy.t`, `differential.t` and `faults.t`.
- **Hook reply validation:** `isError` may be absent, `false` or `null`; any
  other value is `Unavailable`. R0 rejects any `structuredContent` field
  (including `null`), while P0 treats `null` as absent. O0/H0 follow R0 and
  reject any `structuredContent` field; `faults.t` asserts both R0/O0/H0
  rejection and P0's documented leniency.
- **No Prolog integration in O0/H0:** Both use native policy engines. The
  engine-independent conceptual interface for later Trealla/XSB work is not
  implemented here; no `common/policy.pl` was added.
- **No `controls/rust` copy:** R0 and R1 build from the existing `latchguard/`
  tree to avoid duplicating production sources.

## Observed baseline deviations (not fixed, to preserve production behavior)

- **P0 >8 entry denial defect:** `latchguard-swipl/prolog/policy.pl`
  `scope_message/2` calls `append/3` without importing it from `library(lists)`
  (only `member/2` is imported). With more than 8 allow entries, denial
  formatting fails, so the hook reports `Unavailable` instead of quoting the
  first eight entries and `(+N more)`. R0, O0 and H0 produce the canonical
  message. `policy.t` marks this as a `TODO` expected failure for P0.
- **R0 unknown service protocol version:** R0's rmcp client accepts an unknown
  `protocolVersion` in the service `initialize` result. P0, O0 and H0 reject it.
  `faults.t` marks this as a `TODO` expected failure for R0.
- **P0 `structuredContent: null` leniency:** P0's hook accepts a result with
  `structuredContent: null` as equivalent to absent; R0's rmcp client rejects
  it and O0/H0 follow R0. `faults.t` asserts R0/O0/H0 rejection and P0's
  observed acceptance.
- **P0 missing runtime launcher:** When `swipl` is not on `PATH`, the unmodified
  SWI shell launcher exits 127 with a shell error instead of exit 2 with
  `UNAVAILABLE`. It does not permit; the exit code differs from the canonical
  contract. `faults.t` checks only that it fails closed for P0.
- **P0 denial text spacing:** SWI's JSON writer emits a space after the colon in
  `{"hookSpecificOutput": {...}}`; parsed JSON is identical to R0/O0/H0.
- **Strictness of O0/H0 versus R0:** R0 accepts a repeated key inside nested
  `tool_input` (last value wins) and repeated unknown top-level fields. O0/H0
  reject duplicate keys at every depth, and reject JSON nesting over 128 levels
  (R0 accepts the tested deeply nested unknown field). O0/H0 match P0's duplicate
  rejection and choose the fail-closed strict behavior. `differential.t` tests
  the shared corpus across all 16 pairings and checks the O0/H0 strictness
  claims separately.
- **Large unused number:** P0 rejects `1e9999` in an unused field while R0/O0/H0
  accept the raw lexeme; this value cannot authorize anything. O0/H0 only
  interpret integer lexemes for the policy `version` check.

## Benchmark limitations

- Pilot only: `TREEHALLA_SAMPLES=10` (30 observations per configuration and
  workload) instead of the required 1,000 cold / 10,000 persistent samples.
  No warmup exclusions; medians and p95 in
  `benchmarks/results/summary-pilot-o0-h0.csv`. R0 is Cargo debug output, R1 is
  Cargo release, P0 is SWI-Prolog 9.2.9, O0 is `odin -o:speed`, H0 is `ghc -O2`.
- Measurements are end-to-end cold hook process costs on the same machine;
  persistent-service throughput, RSS, allocation counts and compilation timings
  were not measured.
- No architecture recommendation follows from these pilot results.

## Documentation deviation

`README.md` and `STATUS.md` replace the earlier checkpoint text. Historical
evidence files in `evidence/` remain; new evidence files are added alongside
them. The specification mentioned `tests/fixtures/`; fixtures are inline in the
Perl test files and `tests/lib/Latchguard.pm` instead of separate data files.
