# Experimental status

R0 and P0 passed all 31 native Rust regression tests, 39 SWI-Prolog policy
acceptance cases, and the historical 52-case hook comparison across four
client/server pairings. Existing Python suites were executed unchanged for
historical reproduction. Independent Perl parity remains incomplete.

R1 is the existing Rust implementation built with the default release profile.
It introduces no source-level optimization. The Perl cold-hook benchmark adds
interleaved raw measurements for R0, R1 and P0.

R2, O0, T1, T2, X1, X2, H0 and R3 remain unimplemented. Odin, Trealla, XSB and
GHC were absent from PATH. No installation attempt has established that they
are unavailable for this environment. These are pending work, not proven
infeasible configurations. No allocation, sanitizer, fuzz, RSS or full benchmark
campaign was completed. The pilot does not satisfy TH05. TH01 remains incomplete
because the full independent oracle and mutation controls are outstanding.

Reproduction commands from the repository root follow.

```
(cd latchguard && cargo test --locked --offline --workspace)
(cd latchguard && cargo build --locked --offline --release --workspace)
python3 latchguard-swipl/tests/policy_acceptance.py
python3 latchguard-swipl/tests/compare.py latchguard
TREEHALLA_SAMPLES=10 perl research/treehalla/benchmarks/run.pl
```

Recorded logs are in evidence/. Raw pilot data is in benchmarks/results/.
