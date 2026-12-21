# Decisions and deviations

This file records implementation choices, environmental constraints and
deviations from `SPECIFICATION.md` for this checkpoint. Production code under
`latchguard/` and `latchguard-swipl/` was not modified.

## Scope delivered in this checkpoint

- Toolchains installed user-space (no root/sudo; `no-new-privileges` prevents
  package installation) under `.tooling/` at the repository root: Rust 1.100.0,
  GHC 9.12.5, Odin `dev-2026-12` nightly `709b1cf`, clang 18.1.3, SWI-Prolog
  9.2.9, Trealla v4.1.9 (`tpl` and `libtrealla.a`), XSB 5.1.0 Green Tea
  (`xsb` and `libxsb.so`) and Souffle 2.5 (interpreter, with the runtime
  `libncurses6` library). `.tooling/setup.sh` reproduces the installation with
  stages `rust ghc odin clang swipl trealla xsb souffle wrappers`; wrappers in
  `.tooling/bin` are linked from `~/.local/bin`; `.tooling/env.sh` sets `PATH`,
  `RUSTUP_HOME`, `CARGO_HOME` and `LIBRARY_PATH`. Sources, versions and
  checksums are in `dependencies.lock` and `toolchains.lock`.
- Controls: R0 (Cargo debug), R1 (Cargo release) and P0 (SWI-Prolog, unmodified
  production plugin) reproduced.
- Implemented configurations: R2 (minimal Rust native), R3 (minimal Rust with
  embedded Trealla), O0 (native Odin), H0 (native Haskell), T1 (Odin +
  Trealla isolated process), T2 (Odin + Trealla embedded), X1 (Odin + XSB
  isolated process), X2 (Odin + XSB embedded through a minimal C shim) and
  D0 (Odin + Souffle Datalog isolated process). No configuration is left
  intentionally simulated or omitted.
- Independent verification remains in core Perl only (`tests/hook.t`,
  `policy.t`, `protocol.t`, `differential.t`, `faults.t`, `lifecycle.t`, plus
  `tests/lib/Latchguard.pm` and `tests/lib/fault_peer.pl`). No new Python
  implementation or test code was added. Existing Rust, SWI-Prolog, Python
  comparison fixtures and historical evidence were preserved.
- Cold-hook and persistent-service comparison extended to all twelve
  configurations; footprint, memory and pilot benchmark evidence recorded in
  `benchmarks/results/` and `evidence/`.

Not covered in this checkpoint: full 1,000/10,000-sample benchmark campaign,
sanitizer/fuzz diagnostics, allocation-exhaustion tests, mutation-control
fixtures, host Tier I acceptance integration, Python verification archival and
production migration. Embedded engine calls rely on the hook's eight-second
watchdog for timeout, as allowed by SPEC §10.

## Toolchain environment decisions

- Toolchains live under `.tooling/` at the repository root, ignored by git;
  `.tooling/setup.sh` is committed and reinstalls the pinned versions.
  `~/.local/bin` symlinks point at `.tooling/bin` wrappers. Wrappers resolve
  their own symlink target with `readlink -f`, so they also work through
  `~/.local/bin` without sourcing `env.sh`.
- GHC bindist documentation and profiling libraries were removed after
  installation to save disk space. Linking on this container needs
  `LIBRARY_PATH=.tooling/lib` (set by `.tooling/env.sh`) because only the
  runtime `libgmp.so.10` is present and `.tooling/lib/libgmp.so` is a symlink
  to it. A standard GHC installation uses the system `libgmp` development
  package.
- The Rust launcher wrappers use `#!/bin/bash` because `/bin/sh` (dash) drops
  environment variables with hyphens such as `CARGO_BIN_EXE_latchguard-hook`.
- Odin uses the extracted clang 18.1.3 as linker driver. O0 and all Odin
  engine services keep Odin runtime bounds checks enabled.
- Trealla was built with `NOFFI=1 NOSSL=1 NOTTY=1 NOTHREADS=1` (libffi headers
  are absent); the static `libtrealla.a` and `tpl` both run. T2 and R3 link
  `libtrealla.a` statically (no new dynamic library dependency).
- XSB was built from the pinned source zip with `./configure && ./makexsb fast`.
  Its bundled Python/Janus bridge was not configured by that build (a warning
  is printed) and is unused. X1 runs the pinned `xsb` executable; X2 links
  `libxsb.so` through `odin/engines/x2/x2_engine.c`. X2 embeds the build's
  `.tooling/xsb` path as a fallback and an rpath to `libxsb.so`; moving
  `.tooling/` requires rebuilding X2 (or setting `X2_XSB_HOME`).
- Souffle 2.5 is extracted from the pinned Ubuntu 24.04 release `.deb` with
  `libncurses6` extracted alongside it. D0 uses the Souffle interpreter
  (`souffle -F facts -D out policy.dl`). C++ compiled mode is not used because
  the zlib development headers are absent; installing `zlib1g-dev` would be
  required. Souffle's runtime depends on the system `libffi8`, `libgomp1`,
  `libsqlite3-0`, `libstdc++6`, `zlib1g` and `libtinfo6`.
- Binary build outputs are ignored by `research/treehalla/.gitignore` and are
  reproduced with `make -C research/treehalla all` (or individual targets).

## Implementation decisions

- **Odin JSON (O0 and engine services):** `core:encoding/json` typed decoding
  is not assumed equivalent to the strict policy parser. O0 uses a small strict
  RFC 8259 parser in `odin/core/core.odin`: strict UTF-8 validation in
  `json_parse` for every caller (including service replies), duplicate object
  keys rejected at every depth, integer lexeme parsing for `version` (`i64`),
  128-container nesting bound, no float coercion, trailing data rejected,
  request-scoped temp allocator. Returned array/object slices are owned by the
  caller's allocator and are not freed by the parser. Only Odin's core library
  is used (no third-party packages).
- **Haskell JSON (H0):** GHC boot libraries only (base, bytestring, containers,
  unix, process, filepath) with a strict JSON parser/UTF-8 codec in
  `src/Json.hs` and `src/Utf8.hs`; no aeson or other external dependency. GHC
  `-Wall` is clean; binaries are about 1.7 MB and 1.6 MB. Object duplicate
  checks use a `Data.Set`; integer lexemes longer than 19 digits keep their raw
  form without an `Integer` conversion.
- **Rust minimal controls (R2, R3):** standalone `rustc` builds with std only
  and no third-party crates. `controls/rust-min/src/core.rs` and the copied R3
  core implement strict UTF-8/JSON parsing with duplicate-key rejection at all
  depths, 128-container nesting limit, safe big integers, policy validation,
  bounded regular-file reads and exact messages. Hooks use libc FFI for
  `poll`/`waitpid`/`kill` so the eight-second deadline and child cleanup do not
  add a dependency. R2 binaries are about 4.5 MB each; R3 adds
  `src/trealla.rs` FFI and static `libtrealla.a`.
- **Policy loading:** All new implementations resolve the installation root
  from the executable path (`bin/` -> parent, `target/debug|release` -> parent's
  parent, otherwise executable directory), check regular files with descriptor
  `fstat`, open with non-blocking flags so a swapped FIFO cannot block the
  read, read at most 65,537 bytes, validate UTF-8 and re-read the policy on
  every decision. `--scope` prints the notice or `UNAVAILABLE` with exit 0.
- **Hook/service architecture:** The hook spawns the sibling service binary,
  performs the four-step stdio exchange (`initialize`, initialized
  notification, `tools/call`), validates response id, version, shape and
  verdict, and uses a monotonic eight-second deadline. On timeout the child is
  killed and reaped. Neither binary opens a listener or runs shell commands.
- **Odin bounds:** Keep Odin bounds checks in all builds. 2 MiB service
  request-line bound and 256 KiB hook response-line bound (262,144 bytes
  excluding the newline accepted; 262,145 rejected).
- **Haskell bounds:** 2 MiB request-line bound, 256 KiB hook response-line
  bound (same exact-boundary semantics) and 128-container nesting bound.
  Bounded readers request at most the remaining allowance plus one probe byte,
  so oversized input is not consumed in large chunks past the limit. Output
  write failures are caught; a failed permit write falls back to the canonical
  `UNAVAILABLE` / exit 2 path. Policy handles and spawned children are closed
  and reaped on exceptions. `--scope` write failure exits 1 rather than
  crashing with an uncaught exception.
- **Hook reply validation:** `isError` may be absent, `false` or `null`; any
  other value is `Unavailable`. Any `structuredContent` field (including
  `null`) is `Unavailable` for R0/O0/H0/R2/R3/engine variants; P0 accepts
  `null` as a documented baseline leniency. Raw invalid UTF-8 in a reply
  (ignored field or denial reason) is rejected as `Unavailable` by all strict
  implementations.
- **No Prolog integration in O0/H0:** Both use native policy engines.
- **T1/T2 Trealla engine protocol:** Untrusted allow entries and the request
  command are sent only as lowercase hex of their UTF-8 bytes to fixed trusted
  predicates (`configs/T1/prolog/policy.pl`, `configs/T2/prolog/policy.pl`).
  No agent-controlled string is ever inserted as Prolog source. T1 spawns
  `tpl` directly in a new process per authorization with a 4-second internal
  deadline and accepts only the exact marker line. T2 embeds `libtrealla.a`
  via `pl_create`/`pl_consult`/`pl_query` in the service process, loads the
  trusted program from the install root, suppresses engine printing, checks a
  single deterministic answer, and destroys the engine on shutdown. T2 has no
  internal per-call timeout; the hook's eight-second deadline kills the service.
- **X1/X2 XSB engine protocol:** X1 creates a private mode-0700 temp directory
  per authorization, copies the trusted program there, writes only integer
  byte lists as a Prolog term, spawns `xsb` directly with `--nobanner
  --quietload --noprompt -e ...` in that directory, accepts only one exact
  marker, has a 5-second internal deadline and removes the directory on every
  normal path. X2 embeds XSB through `odin/engines/x2/x2_engine.c` (XSB
  `cinterf.h`, `xsb_init_string`, `xsb_query`, `xsb_close`); it copies the
  trusted program to a temporary directory only for consultation, passes only
  service-generated hex atoms in queries, redirects XSB C stdio away from the
  protocol stream, and treats any engine error/extra answer as unavailable.
  X2 has no internal per-call timeout; the hook watchdog terminates the
  service. XSB is licensed LGPL-2.0.
- **D0 Datalog engine protocol:** `configs/D0/datalog/policy.dl` checks
  `permitted(cmd) :- allow(cmd), request(cmd).` on hex symbols. Each
  authorization creates a unique private `0700` temp directory under `TMPDIR`
  (default `/tmp`), writes `allow.facts` and `request.facts`, runs the Souffle
  wrapper directly (no shell) with a 5-second deadline, reads the bounded
  `permitted.csv` output (`hex(request)` = permit, empty = deny, anything else
  = unavailable), and removes files/directories on every normal path. If the
  service is killed mid-call by the hook watchdog, a unique temp directory can
  remain; it never affects authorization.
- **Commands over 128 bytes:** New engine-backed services deny them without
  consulting the engine, because no validated policy entry (maximum 128 bytes)
  can match them exactly. Non-Bash tools, missing commands and non-string
  commands deny without an engine call, matching O0's `policy_permits`.
- **No `controls/rust` copy:** R0 and R1 build from the existing `latchguard/`
  tree to avoid duplicating production sources.

## Audit fixes applied to O0 and H0

An independent audit found real fail-closed and lifetime gaps in the previous
O0/H0 checkpoint. Both were fixed before the expanded benchmark run:

- O0 now validates UTF-8 inside `json_parse` so
  service reply lines and denial bodies cannot contain raw invalid UTF-8;
  previously a valid reply with an invalid byte in an ignored field could be
  accepted as a permit.
- O0's JSON parser no longer frees the dynamic arrays whose slices it returns,
  removing a latent use-after-free for callers using a freeing allocator.
- O0's policy file open uses non-blocking flags, closing the swap-to-FIFO
  blocking race between `stat` and `fstat`.
- H0's bounded readers now read no more than limit+1 bytes, output failures
  are handled with the canonical fail-closed result, and policy handles and
  spawned children are cleaned up on exceptions.
- `tests/faults.t` now includes invalid-UTF-8 reply modes and `differential.t`
  pins the 127/128 nesting boundary for every strict implementation.
- A second audit of the expanded configurations found that service RPC line
  readers in O0, the Odin engine services and R2/R3 read an 8 KiB chunk before
  checking the 2 MiB bound. All service readers now request at most the
  remaining allowance plus one probe byte; X1/X2 also reject a relative
  `TMPDIR` and fall back to `/tmp`, matching D0.
- Known quality debt (not a correctness failure in the exercised suite): the
  Odin engine services repeat the service loop from O0, and R3 copies the R2
  Rust enforcement modules. A future refactor can share one Odin service
  package and one Rust enforcement core; this checkpoint keeps each
  configuration independently buildable and reviewable.

## Observed baseline deviations (not fixed, to preserve production behavior)

- **P0 >8 entry denial defect:** `latchguard-swipl/prolog/policy.pl`
  `scope_message/2` calls `append/3` without importing it from `library(lists)`
  (only `member/2` is imported). With more than 8 allow entries, denial
  formatting fails, so the hook reports `Unavailable` instead of quoting the
  first eight entries and `(+N more)`. R0, O0, H0 and all new configurations
  produce the canonical message. `policy.t` marks this as a `TODO` expected
  failure for P0.
- **R0 unknown service protocol version:** R0's rmcp client accepts an unknown
  `protocolVersion` in the service `initialize` result. P0, O0, H0 and all new
  configurations reject it. `faults.t` marks this as a `TODO` expected failure
  for R0.
- **P0 `structuredContent: null` leniency:** P0's hook accepts a result with
  `structuredContent: null` as equivalent to absent; R0 and the strict
  implementations reject any `structuredContent` field. `faults.t` asserts
  both behaviors.
- **P0 missing runtime launcher:** When `swipl` is not on `PATH`, the unmodified
  SWI shell launcher exits 127 with a shell error instead of exit 2 with
  `UNAVAILABLE`. It does not permit; the exit code differs from the canonical
  contract. `faults.t` checks only that it fails closed for P0.
- **P0 denial text spacing:** SWI's JSON writer emits a space after the colon in
  `{"hookSpecificOutput": {...}}`; parsed JSON is identical to R0/O0/H0.
- **P0 hook cleanup flakiness under heavy concurrent load:** During one
  overloaded parallel test run, the unmodified P0 hook timed out on one fault
  mode; it passed when run alone. No production change was made.
- **Strictness versus R0:** R0 accepts a repeated key inside nested
  `tool_input` (last value wins) and repeated unknown top-level fields. All
  strict implementations (O0, H0, R2, R3, T1, T2, X1, X2, D0) reject duplicate
  keys at every depth and nesting over 128 containers. `differential.t` tests
  the shared corpus across base pairings and checks strictness separately.
- **Large unused number:** P0 rejects `1e9999` in an unused field while
  R0/O0/H0/new implementations accept the raw lexeme; this value cannot
  authorize anything. New implementations only interpret integer lexemes for
  the policy `version` check.

## Benchmark limitations

- Cold-hook measurements use `TREEHALLA_SAMPLES=50` per batch (three batches =
  150 observations per configuration and workload), below the specification's
  minimum of 1,000. Persistent-service measurements use
  `TREEHALLA_PERSISTENT_SAMPLES=200` (200 observations per workload), below the
  specification's minimum of 10,000. No warmup exclusions for cold hooks;
  persistent sessions use five warmup calls. Raw CSVs and summaries are in
  `benchmarks/results/`.
- Measurements are on the same container host recorded in
  `evidence/machine.txt`. Cold-hook elapsed time includes Perl process launch,
  hook processing, child service startup/shutdown, engine process startup for
  isolated engines, and output collection. Persistent-service measurements
  measure sequential tools/call round trips over an already initialized stdio
  session, including Perl harness overhead.
- RSS measurements cover the persistent private service process only; engine
  child processes used by isolated T1/X1/D0 configurations are not included.
  Peak RSS is sampled with `/proc/<pid>/status` `VmHWM`. Allocation counts and
  compilation-time measurements were not taken.
- No sanitizer, fuzz or mutation-control work was done. No host acceptance or
  production migration claim is made.

## Documentation deviation

`README.md`, `STATUS.md`, `DECISIONS.md` and evidence files describe this
expanded checkpoint. Historical evidence files remain in `evidence/`. The
specification mentioned `tests/fixtures/`; fixtures are inline in the Perl
test files and `tests/lib/Latchguard.pm` instead of separate data files.
