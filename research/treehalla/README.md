# Treehalla

Experimental branch `research/treehalla` starts at LATCHGUARD v0.2.0 commit
`07c7ab1d9f2c9808438cd2e6fdea1ee1f2b7b528`. See [the supplied plan](SPECIFICATION.md).

## Reproduce the initial TH01 checks

From the repository root with the example policies unchanged and the locked Cargo dependencies cached, run

```sh
(cd latchguard && cargo build --locked --offline --workspace)
perl research/treehalla/tests/hook.t
```

The runner uses core Perl modules and a fresh working directory. It compares
exit status and both output streams with explicit expectations. R0 and P0
each passed nine cases. See [TAP output](evidence/hooks.tap) and
[tool versions](toolchains.lock). Existing Rust dependencies remain pinned in
[latchguard/Cargo.lock](../../latchguard/Cargo.lock). No new external libraries.

## Limits

This checkpoint establishes the branch and initial hook checks only. No
pre-implementation failure was recorded for these existing controls. TH01
still needs mutation controls, wider policy and protocol coverage, fault and
lifecycle tests and full parity verification. No host acceptance claim is made.

R1, R2, O0, T1, T2, X1, X2, H0 and R3 are pending the verification milestone.
Odin, Trealla, XSB and GHC were absent from PATH during the initial check.
TH02 through TH05 remain open, including dependency review, diagnostics,
benchmarks and architectural evaluation. No migration recommendation follows
from these checks.
