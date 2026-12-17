# Cold hook measurements

Run from the repository root after debug and release builds.

```
perl research/treehalla/benchmarks/run.pl > research/treehalla/benchmarks/results/full.csv
```

The default is three batches of 1,000 samples per configuration and workload.
The checked-in pilot uses TREEHALLA_SAMPLES=10, giving 30 observations per
configuration and workload. No warmups are excluded. Order reverses on alternate
samples. Elapsed monotonic time includes Perl process launch, hook processing,
child service startup and shutdown, and output collection. These are end-to-end
hook costs. The unavailable workload sends malformed input, so it measures early
hook rejection rather than policy loading failure. Permit and denial use the
unchanged example policy. R1 is the incumbent implementation built with Cargo's
default release profile. P0 uses SWI-Prolog 9.2.9. R0 uses Cargo debug output.

These pilot samples are below the specification's minimum sample count.
No architecture recommendation is justified by these samples alone.
