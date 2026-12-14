# Latchguard v0.1 — historical evidence

These files record the v0.1 demonstration, whose only authorized request was
`Bash("printf LATCHGUARD_OK")`. They come from `latchguard-v0.1-rust-swipl-handoff.zip`
(SHA-256 `707f3793…839e`, 37/37 checksums verified in D03) and were copied here byte for byte,
so the working trees hold only current code. Their original archive paths are listed below.

| File | Original archive path | Content |
|---|---|---|
| `host-acceptance-claude-2.1.332.md` | `latchguard/tests/claude-integration.md` | v0.1 host acceptance log, 14 cases, Claude Code 2.1.332 |
| `swipl-comparison-results.json` | `latchguard-swipl/results.json` | v0.1 interoperability and timing measurements |
| `rust-host-results.txt` | `latchguard-swipl/tests/rust-host-results.txt` | v0.1 per-case result list, Rust |
| `swipl-host-results.txt` | `latchguard-swipl/tests/swipl-host-results.txt` | v0.1 per-case result list, SWI-Prolog |
| `design-plan-2026-11-27.md` | `latchguard/docs/plans/2026-11-27-latchguard-v0.1.md` | v0.1 design and implementation plan |

Read these as provenance, not as current evidence. They were produced on other machines
(glibc 2.41, kernel 6.18) and describe behavior that v0.2 replaced: one hardcoded command, no
policy file. The v0.2 results are in `d05-evidence/`; the accepted v0.1 rerun is in
`d03-evidence/` with `D03-VERIFICATION-REPORT.md`.

Historical records are archived unedited. Paths inside them refer to the v0.1 layout.
