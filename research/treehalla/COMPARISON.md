# Comparative evaluation — Treehalla checkpoint 2026-12-21

This report compares the implemented configurations for the **current literal
authorization policy** (the v0.2.0 catalog and exact-match rule). It is a
checkpoint evaluation, not a production migration decision. Production code in
`latchguard/` and `latchguard-swipl/` was not modified.

## 1. Configuration register

| ID | Enforcement | Policy engine | Integration | Status |
|---|---|---|---|---|
| R0 | Rust (Cargo debug) | Native Rust | Production architecture | Existing control, unchanged |
| R1 | Rust (Cargo release) | Native Rust | Production architecture | Existing control, unchanged |
| R2 | Minimal Rust (`rustc`, std only) | Native Rust | Matched lightweight architecture | Implemented, passing |
| R3 | Minimal Rust | Trealla v4.1.9 | Embedded `libtrealla.a` | Implemented, passing |
| P0 | SWI-Prolog 9.2.9 | SWI-Prolog | Production architecture | Existing control, unchanged |
| O0 | Odin (`-o:speed`, bounds checks kept) | Native Odin | Matched lightweight architecture | Implemented, passing |
| H0 | GHC 9.12.5 (`-O2 -Wall`) | Native Haskell | Matched lightweight architecture | Implemented, passing |
| T1 | Odin | Trealla v4.1.9 | Isolated `tpl` process | Implemented, passing |
| T2 | Odin | Trealla v4.1.9 | Embedded `libtrealla.a` | Implemented, passing |
| X1 | Odin | XSB 5.1.0 | Isolated `xsb` process | Implemented, passing |
| X2 | Odin | XSB 5.1.0 | Embedded `libxsb.so` via minimal C shim | Implemented, passing |
| D0 | Odin | Souffle 2.5 Datalog | Isolated `souffle` process | Implemented, passing |

## 2. Correctness gate (eligibility)

The eleven configurations in the independent Perl harness (R0, P0, O0, H0, R2,
R3, T1, T2, X1, X2, D0) were exercised with the core-Perl suite, and all suites
exited 0. R1 shares the unmodified production source with R0 and was built and
benchmarked; it was not separately added to the harness list because it has the
same baseline behavior as R0.

- `policy.t`: 123 assertions per configuration (11 configurations; P0 has one
  documented `TODO` for its unchanged >8-entry denial defect).
- `protocol.t`: 202 assertions per configuration.
- `lifecycle.t`: 29 assertions per configuration.
- `differential.t`: 46 top-level subtests — all 16 pairings of the four base
  implementations, the new configurations paired with the shared O0 hook and
  service, and strictness/boundary checks (including the 127/128 nesting
  boundary and 30,000-key / 100,000-digit adversarial events).
- `faults.t`: 25 faulty-peer modes, timeout cleanup, 2 MiB request-line bound,
  256 KiB reply-line bound, invalid-UTF-8 replies, structured-content
  rejection and missing/non-executable service cases; P0/R0 baseline behavior
  is asserted as documented in `DECISIONS.md`.
- `hook.t`: 18 assertions for the unchanged R0 and P0 controls.

No configuration fails a required authorization invariant in the exercised
suite. R0 and P0 retain their documented, unmodified baseline deviations
(unknown protocol version acceptance in R0; >8-entry denial defect, null
structured-content leniency and missing-runtime exit 127 in P0). O0 and H0
also received a hardening pass after an independent audit: UTF-8 validation
for every JSON parse, corrected parser slice ownership, non-blocking policy
open, bounded H0 reads, caught output failures and exception-safe cleanup.

## 3. Measurements

Host and toolchains are recorded in `evidence/machine.txt`,
`evidence/toolchains.txt`, `dependencies.lock` and `toolchains.lock`.
Raw data: `benchmarks/results/cold-all.csv`,
`benchmarks/results/persistent-all.csv`,
`benchmarks/results/memory-all.csv`; summaries in
`benchmarks/results/summary-*-all.csv`.

### 3.1 Cold hook latency (median ms, 150 observations per cell)

End-to-end hook invocation: includes Perl process launch, hook, child service
startup, isolated engine startup where applicable, and output collection. Three
batches of 50 samples; configuration order reverses on alternate samples. This
is below the specification's 1,000-sample minimum.

| Config | Stack | Permit | Deny | Unavailable |
|---|---|---:|---:|---:|
| R2 | Minimal Rust native | 3.408 | 3.401 | 2.456 |
| O0 | Odin native | 3.739 | 3.560 | 2.382 |
| R1 | Rust release control | 4.843 | 5.556 | 2.944 |
| H0 | Haskell native | 5.425 | 5.931 | 3.471 |
| R0 | Rust debug control | 7.592 | 7.924 | 3.133 |
| D0 | Odin + Souffle (isolated) | 20.292 | 20.718 | 2.478 |
| X2 | Odin + XSB embedded | 31.593 | 31.836 | 2.626 |
| R3 | Rust + Trealla embedded | 36.918 | 36.196 | 2.610 |
| T2 | Odin + Trealla embedded | 39.270 | 41.802 | 2.712 |
| T1 | Odin + Trealla isolated | 44.897 | 41.083 | 2.662 |
| X1 | Odin + XSB isolated | 97.011 | 100.376 | 2.595 |
| P0 | SWI-Prolog control | 192.706 | 179.691 | 77.773 |

### 3.2 Persistent-service latency (median ms, 200 observations per cell)

Sequential `tools/call` round trips over one initialized stdio session, after
five warmup calls. Includes Perl harness I/O overhead. This is below the
specification's 10,000-sample minimum.

| Config | Permit | Deny | Unavailable | Permit throughput (calls/s) |
|---|---:|---:|---:|---:|
| R2 | 0.109 | 0.240 | 0.100 | ~9,170 |
| R3 | 0.127 | 0.304 | 0.117 | ~7,870 |
| T2 | 0.147 | 0.261 | 0.113 | ~6,800 |
| R1 | 0.192 | 0.328 | 0.209 | ~5,210 |
| O0 | 0.218 | 0.427 | 0.218 | ~4,590 |
| X2 | 0.225 | 0.330 | 0.110 | ~4,440 |
| H0 | 0.291 | 0.409 | 0.218 | ~3,440 |
| P0 | 0.387 | 0.592 | 0.297 | ~2,560 |
| R0 | 0.467 | 0.644 | 0.467 | ~2,140 |
| D0 | 12.871 | 12.992 | 0.172 | ~78 |
| T1 | 33.244 | 29.684 | 0.173 | ~30 |
| X1 | 73.304 | 79.045 | 0.102 | ~14 |

Unavailable in persistent mode means the policy file was made invalid after
initialization, so the service rejects before invoking any engine.

### 3.3 Memory, footprint and build time

RSS is the persistent service process only (`/proc/<pid>/status`, kB); isolated
engine children are not included.

| Config | Hook + service binary bytes | Runtime assets needed | Idle RSS kB | Peak RSS kB | Clean build ms |
|---|---:|---|---:|---:|---:|
| O0 | 372,688 + 356,208 = 728,896 | None beyond libc/libm | 2,036 | 2,108 | 10,689 |
| T1 | 372,688 + 395,232 = 767,920 | Trealla `tpl` 3.5 MB | 2,116 | 2,256 | 10,886 |
| T2 | 372,688 + 3,966,984 = 4,339,672 | Static Trealla inside service | 9,068 | 9,360 | 11,006 |
| X1 | 372,688 + 416,376 = 789,064 | XSB tree 60 MB | 2,128 | 2,280 | 11,536 |
| X2 | 372,688 + 383,160 = 755,848 | XSB tree 60 MB + `libxsb.so` | 15,452 | 15,520 | 11,775 |
| D0 | 372,688 + 416,880 = 789,568 | Souffle tree 21 MB | 2,148 | 2,244 | 11,566 |
| R2 | 4,621,360 + 4,565,784 = 9,187,144 | None beyond libc/libgcc | 2,156 | 2,176 | 1,027 |
| R3 | 4,621,360 + 8,185,336 = 12,806,696 | Static Trealla inside service | 8,852 | 9,032 | 930 |
| H0 | 1,742,144 + 1,620,880 = 3,363,024 | GHC runtime libs + libgmp | 4,124 | 4,944 | 2,639 |
| P0 | 299 + 303 launchers | SWI-Prolog tree 30 MB | 8,476 | 11,364 | (unchanged) |
| R0 | 61,350,520 + 58,728,544 | Cargo debug build | 6,964 | 7,148 | (unchanged) |
| R1 | 4,912,128 + 4,615,456 = 9,527,584 | None beyond libc | 4,628 | 4,696 | (unchanged) |

Source lines (`evidence/source-loc.txt`): O0 shared implementation 1,666;
H0 1,235; R2 1,475; R3 1,730; T1/T2/X1/D0 Odin service copies 481–523 plus
41–72 lines of trusted Prolog (or 19 lines of Datalog for D0); X2 471 Odin +
290 C + 72 Prolog; unchanged P0 plugin 356; independent Perl verification
1,931.

## 4. Analysis against the specification criteria

- **Security assurance and correctness:** All eligible configurations pass the
  same black-box conformance suite. Native and embedded configurations share
  the strict fail-closed contract. Engine-backed configurations add a foreign
  runtime/FFI boundary; T2/R3 embed Trealla with only generated hex data
  crossing into a fixed predicate; X2 adds a 290-line C shim and an LGPL
  runtime; D0 adds a Souffle process, temporary fact files and a larger
  runtime dependency. Isolated engines keep the trusted predicate out of the
  service process but require process lifecycle and temp-directory cleanup.
- **Auditability and comprehensibility:** O0's shared core/protocol/hook/
  service is 1,666 lines with no third-party packages; R2 is 1,475 lines of
  std-only Rust; H0 is 1,235 lines of Haskell using boot libraries. The
  engine-backed variants duplicate the service shell around a small trusted
  policy program, increasing review surface and runtime trust base.
- **Runtime reliability:** All configurations pass lifecycle, concurrency,
  fault-injection and timeout-cleanup tests. Embedded engines rely on the
  hook watchdog for per-call timeout; isolated engines have their own child
  deadline and cleanup. The P0 hook showed one timeout under an overloaded
  parallel test run; it passed when run alone. No production change was made.
- **Dependency and distribution footprint:** O0 is smallest (about 0.73 MB of
  binaries, no runtime assets). R2/R1 are about 9.2–9.5 MB; H0 about 3.4 MB
  plus GHC runtime libraries; embedded Trealla adds about 3.6 MB to a native
  binary; XSB adds a 60 MB tree and LGPL obligations; Souffle adds a 21 MB
  tree; SWI adds a 30 MB tree.
- **Execution performance:** Native R2, O0, R1 and H0 are in the same
  millisecond class for cold hooks (3.4–5.9 ms permit/deny) and sub-millisecond
  for persistent requests. Every Prolog/Datalog engine option is slower in
  cold hooks because of engine startup/configuration, except embedded Trealla/
  XSB still pay service startup and engine initialization. In persistent mode,
  embedded T2 (0.147 ms) and R3 (0.127 ms) are close to native, while isolated
  T1 (33 ms), X1 (73 ms) and D0 (12.9 ms) pay per-request process cost. P0 is
  slowest in cold mode (about 180–193 ms).
- **Deployment portability:** O0 needs only the built binaries on the target;
  R2/R3 need libc/libgcc; H0 needs the GHC runtime and libgmp; P0/X1/X2/D0/T1
  need their runtime tree (or static Trealla for T2/R3). X2's build embeds the
  current `.tooling` path and an rpath unless rebuilt/overridden with
  `X2_XSB_HOME`.
- **Policy extensibility:** The current literal policy reduces to exact
  membership in every stack. A future need for recursive or rule-based policy
  would favor a Prolog/Datalog engine; among those, embedded Trealla (T2/R3)
  has the best measured persistent latency and a small MIT-licensed static
  footprint, while X2/X1/D0 add larger runtimes.
- **Maintenance burden:** Native O0/R2/H0 have one implementation to maintain
  and no engine compatibility layer. Engine-backed configurations need the
  trusted policy program, engine version pinning, FFI/process handling and
  runtime license review.

## 5. Recommendation for the current implementation

**Primary recommendation: Odin with native policy evaluation (O0).** For the
current narrow literal authorization policy, O0 offers the best overall stack:
it is in the fastest measured native tier (3.74 ms cold permit; 0.218 ms
persistent permit), has the smallest distribution footprint (about 0.73 MB of
binaries and no runtime tree), uses only Odin's core library, keeps bounds
checks enabled, and has the smallest runtime trust base among the compared
stacks. It passes the full conformance, fault, lifecycle and adversarial
suite after the audit fixes.

**Strong alternative: minimal Rust (R2).** R2 is slightly faster in both cold
(3.41 ms permit) and persistent (0.109 ms permit; about 9,170 calls/s) modes,
builds in about one second, and matches the same strict external contract
using std only. Its main trade-off is footprint: about 9.2 MB of binaries
versus 0.73 MB for O0, plus a small libc FFI layer for process deadlines. If
the operator values the Rust ecosystem and build speed more than binary size
and a single small dependency-free core, R2 is the closest alternative.

**If a Prolog policy engine is required:** choose **T2 (Odin + embedded
Trealla)**. It keeps the Odin enforcement surface, adds an MIT-licensed static
engine of about 3.6 MB, and reaches native-like persistent latency (0.147 ms
permit) while retaining fail-closed behavior. T1 is easier to isolate but pays
about 33 ms per decision; X2 is fast in persistent mode (0.225 ms) but adds a
C shim, a 60 MB XSB tree and higher idle memory (15.5 MB); X1 pays about
73 ms per decision. D0 (Souffle) is not justified for the current literal
policy at about 12.9 ms per persistent decision, but remains a working
comparison point if Datalog rules become a requirement.

**Do not use P0 as the production candidate for this policy:** it is the
slowest cold implementation measured here and carries unchanged baseline
defects.

## 6. Limits of this conclusion

- Correctness is established by the independent Perl suite, not by formal
  proof, fuzzing, sanitizers or mutation controls. Allocation exhaustion,
  RSS of isolated engine children and compilation-time isolation for R0/R1
  were not measured.
- Sample counts are below the specification minimum (150 cold observations
  per cell, 200 persistent observations per cell). Absolute timings on this
  shared container are higher than the earlier pilot and should not be
  compared across hosts; the relative ranking within this run is the
  evidence used.
- Only the current literal authorization policy was evaluated. More expressive
  recursive policy workloads remain subsequent research.
- No host Tier I acceptance run, Python verification retirement or production
  migration was performed. Production migration requires separate
  authorization from Anja Evermoor.
- The six Odin engine services repeat the service loop from O0, and R3 copies
  the R2 Rust enforcement modules. This duplication increases maintenance
  cost but does not change the measured behavior; deduplication is a
  follow-up refactor.
- The P0 control hook was intermittently slow enough to time out under heavy
  repeated differential/fault runs with another service; it passed on retry
  and in isolated repetitions. Production P0 code was not modified.
