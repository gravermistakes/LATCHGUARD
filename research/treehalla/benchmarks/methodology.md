# Comparative measurements

Run from the repository root after building all hook/service binaries with the
pinned toolchains loaded (`. .tooling/env.sh`):

```sh
(cd latchguard && cargo build --locked --workspace && cargo build --locked --release --workspace)
make -C research/treehalla all
TREEHALLA_SAMPLES=50 perl research/treehalla/benchmarks/run.pl > research/treehalla/benchmarks/results/cold-all.csv
TREEHALLA_PERSISTENT_SAMPLES=200 perl research/treehalla/benchmarks/persistent.pl > research/treehalla/benchmarks/results/persistent-all.csv
perl research/treehalla/benchmarks/memory.pl > research/treehalla/benchmarks/results/memory-all.csv
perl research/treehalla/benchmarks/summarize.pl research/treehalla/benchmarks/results/cold-all.csv > research/treehalla/benchmarks/results/summary-cold-all.csv
perl research/treehalla/benchmarks/summarize.pl research/treehalla/benchmarks/results/persistent-all.csv > research/treehalla/benchmarks/results/summary-persistent-all.csv
```

## Cold hooks

`run.pl` loops three batches; within each batch it runs every configuration and
workload in order, reversing configuration order on alternate samples. Each
observation includes Perl process launch, hook processing, child service
startup/shutdown, isolated engine process startup where applicable, and output
collection. The unavailable workload sends malformed input (`{`), so it
measures early hook rejection rather than policy loading failure. All
configurations use the unchanged example policy with `pwd` (permit) and `ls`
(deny).

Configurations and roots:

| ID | Hook binary | Policy root |
|---|---|---|
| R0 | `latchguard/target/debug/latchguard-hook` | `latchguard/` |
| R1 | `latchguard/target/release/latchguard-hook` | `latchguard/` |
| R2 | `research/treehalla/controls/rust-min/bin/latchguard-hook` | `.../controls/rust-min/` |
| R3 | `research/treehalla/controls/rust-trealla/bin/latchguard-hook` | `.../controls/rust-trealla/` |
| P0 | `latchguard-swipl/bin/latchguard-hook` | `latchguard-swipl/` |
| O0 | `research/treehalla/odin/bin/latchguard-hook` | `research/treehalla/odin/` |
| H0 | `research/treehalla/controls/haskell/bin/latchguard-hook` | `.../controls/haskell/` |
| T1/T2/X1/X2/D0 | `research/treehalla/configs/<ID>/bin/latchguard-hook` | `research/treehalla/configs/<ID>/` |

No warmups are excluded for cold hooks. The checkpoint used 50 samples per
batch (150 observations per configuration and workload), below the
specification's 1,000-sample minimum.

## Persistent services

`persistent.pl` installs a disposable plugin tree per configuration (the same
`Latchguard::install` helper used by the conformance suite), starts one private
MCP service, initializes it, sends five warmup `tools/call` permit requests,
then sends 200 sequential permit calls, 200 deny calls, and after replacing
`policy.json` with an invalid policy, 200 unavailable calls. Latency is the
wall-clock time around each `mcp_call` including Perl JSON encoding/decoding
and stdio transfer. The checkpoint used 200 observations per workload, below
the specification's 10,000-request minimum.

## Memory

`memory.pl` starts one service per configuration, initializes it, reads
`VmRSS` from `/proc/<pid>/status` (idle), sends 20 alternating permit/deny
calls, then reads `VmHWM` (peak) and `VmRSS` (retained). It measures the
persistent service process only; child `tpl`/`xsb`/`souffle` processes used by
isolated engines are not included. Embedded engine memory is inside the
service process and is included.

## Optimization settings

R0 is Cargo debug output; R1 is Cargo's default release profile. R2/R3 are
built with `rustc --edition=2021 -C opt-level=3` and no external crates; R3
links static `libtrealla.a`. P0 uses SWI-Prolog 9.2.9. O0 and all engine
services are built with `odin build ... -o:speed` with bounds checks retained.
H0 is built with `ghc -O2 -Wall`. T1 runs `tpl` (Trealla 4.1.9) per decision;
T2 links `libtrealla.a`; X1 runs `xsb` (XSB 5.1.0) per decision; X2 links
`libxsb.so` through its C shim; D0 runs the Souffle 2.5 interpreter with
temporary fact files.

## Limitations

These are checkpoint measurements, not the full specification campaign:
sample counts are below the required minimums, no allocation counts or
compilation-time isolation for R0/R1 were measured, and the host is a shared
container (recorded in `evidence/machine.txt`). Absolute values from earlier
pilot runs on a different host are not directly comparable.
