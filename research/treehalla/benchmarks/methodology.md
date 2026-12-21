# Cold hook measurements

Run from the repository root after building all hook binaries:

```sh
(cd latchguard && cargo build --locked --workspace && cargo build --locked --release --workspace)
make -C research/treehalla odin haskell
perl research/treehalla/benchmarks/run.pl > research/treehalla/benchmarks/results/full.csv
```

The default is three batches of 1,000 samples per configuration and workload.
`TREEHALLA_SAMPLES` overrides the per-batch sample count. The checked-in
`results/pilot.csv` is the earlier TH01 pilot of R0, R1 and P0 at
`TREEHALLA_SAMPLES=10` (30 observations per configuration and workload). The
checked-in `results/pilot-o0-h0.csv` repeats the same pilot with O0 and H0
added, and `results/summary-pilot-o0-h0.csv` records its median and p95.

Configurations use their own installation roots and identical example policy
files at `<root>/policy.json`:

| ID | Hook binary | Policy root |
|---|---|---|
| R0 | `latchguard/target/debug/latchguard-hook` | `latchguard/` |
| R1 | `latchguard/target/release/latchguard-hook` | `latchguard/` |
| P0 | `latchguard-swipl/bin/latchguard-hook` | `latchguard-swipl/` |
| O0 | `research/treehalla/odin/bin/latchguard-hook` | `research/treehalla/odin/` |
| H0 | `research/treehalla/controls/haskell/bin/latchguard-hook` | `research/treehalla/controls/haskell/` |

No warmups are excluded. Configuration order reverses on alternate samples to
reduce ordering bias. Elapsed monotonic time in the runner includes Perl
process launch, hook processing, child service startup and shutdown, and output
collection. These are end-to-end hook costs. The unavailable workload sends
malformed input, so it measures early hook rejection rather than policy loading
failure. Permit and denial use the unchanged example policy with `pwd` and `ls`.

Optimization settings: R0 is Cargo debug output; R1 is Cargo's default release
profile (`opt-level = 3`, thin LTO and one codegen unit are not changed); P0 uses
SWI-Prolog 9.2.9; O0 is built with `odin build ... -o:speed` with bounds checks
retained; H0 is built with `ghc -O2 -Wall`. O0 uses its native policy engine and
H0 uses its native policy engine; neither uses a Prolog runtime. R2, T1, T2, X1,
X2 and R3 are not implemented in this checkpoint.

These pilot samples are below the specification's minimum sample count
(1,000 cold invocations and 10,000 persistent requests per configuration).
Median is the average of the two middle values for even sample counts; p95 uses
the nearest-rank method. No architecture recommendation is justified by these
samples alone.
