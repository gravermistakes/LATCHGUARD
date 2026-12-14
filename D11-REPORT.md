# D11-A — Final prepublication preparation

| Field | Value |
|---|---|
| Deliverable ID | D11-A |
| Collaborator | Tally |
| Status | Prepared; not merged, not tagged, not published |
| Branch | `tally/v0.2-command-policy` |
| Baseline | `90918f3` |
| Release-content commit | `7fffda1` |
| Final candidate commit | this commit (adds this report and `d11-evidence/`) |
| License | Mozilla Public License 2.0, unchanged since `b98b7df` |
| Inference cost | none |

No authorization decision, hook message, policy shape or adapter changed. The changes are
documentation, one distribution script and a `.gitignore` line.

## 1. Compatibility register

`COMPATIBILITY.md` is new. It carries the approved six tiers in order:

| Tier | Hosts |
|---|---|
| I | Goose, Codex, Claude Code, Hermes, OpenClaw |
| II | Pi, OpenCode, Kilo Code, Cline |
| III | GitHub Copilot, Cursor, Kiro, Droid, Antigravity |
| IV | OpenHands, Freebuff |
| V | Gemini CLI, Qwen Code, Kimi Code, Mistral Vibe, Grok Build |
| VI | Grokbot, Roo Code, Crush, Amp, Junie, Aider |

The register says that the tier sets priority for work and resources, not a rigid implementation
order, and that a host can move between tiers. It records that Claude Code 2.1.332 on Linux is the
only tested host, that the host acceptance suite passes 20 of 20 in both trees, and that no adapter
exists for any other host. It also lists the four properties a host must provide: a pre-execution
interception point, the decoded tool name and command, a blocking failure mode, and a session-start
notice channel.

## 2. Links to the register

- `README.md`, "Supported host": the flat list of nine names is replaced by a link to the register.
- `RELEASE-NOTES-v0.2.0.md`, "Supported host": the same replacement.
- `README.md`, repository table: new row for `COMPATIBILITY.md`.

## 3. Demonstration installation and trusted deployment

`README.md` has a new section of that name, and the release notes carry a shorter version. Both
state the difference in one table:

| What changed | Result |
|---|---|
| The plugin stays active, but the policy is missing or invalid | The hook is active, so every request is blocked with `LATCHGUARD: authorization unavailable.` |
| The operator removes or disables the whole plugin | Its hook no longer runs, so it enforces nothing; only the host's own permissions remain. |

The section says that the second row is not a bypass of the gate, it is the gate not running, and
that a trusted deployment needs operator control of the five inputs in `TRUSTED-BOUNDARY.md`.

## 4. Example policy

`latchguard/policy.json` and `latchguard-swipl/policy.json` are now named as an **example policy**
in the root README and in both sub-READMEs, with the instruction to replace it for a real task. The
files themselves are unchanged.

## 5. Lightweight source distribution

New `tools/make-distribution.sh`:

- builds from `HEAD` with `git archive`, so only tracked files enter the archive;
- leaves out `LATCHGUARD-FREEBUFF-HANDOFF.zip` and `latchguard-v0.1-rust-swipl-handoff.zip`, the
  two historical archives;
- keeps `history/v0.1/`, the milestone reports and every evidence directory;
- writes `dist/latchguard-0.2.0.tar.gz`, its `.sha256`, and a per-file `.files.sha256`;
- uses `gzip -9n`, so the same commit gives the same bytes.

`dist/` is ignored by Git. The repository keeps all provenance; the distribution is a subset that
a user can unpack without the 3.5 MB v0.1 archive.

| Archive | Bytes | Files | Entries (with directories) |
|---|---|---|---|
| Repository `git archive` at `7fffda1` | 4,669,440 | 122 | 150 |
| `dist/latchguard-0.2.0.tar.gz` | 355,695 | 120 | 148 (+ root entry) |

The two zip files are 239,043 and 3,655,279 bytes. They are the only difference in content.
The archive checksum is stable: a second run of the script at the same commit gave the same
SHA-256.

## 6. Packaging audit at the final candidate

Evidence: `d11-evidence/P1-distribution.txt`, `d11-evidence/P2-validate.txt`.

| Check | Result |
|---|---|
| `claude plugin validate .` in `latchguard/` | `✔ Validation passed`, no warnings |
| `claude plugin validate .` in `latchguard-swipl/` | `✔ Validation passed`, no warnings |
| Historical zips in the distribution | absent, as designed |
| Forbidden paths (`target/`, `node_modules/`, `__pycache__/`, `*.pyc`, `.env`) | none in the distribution |
| Secret scan, extracted distribution | only `ANTHROPIC_API_KEY="local-fixture"` in the two offline test suites and its quote in the D10 report |
| Secret scan, all tracked files | the same five lines, no other key-shaped string |
| `LICENSE` | MPL-2.0, SHA-256 `3f3d9e00…9b9d04`, last changed in `b98b7df` |
| Plugin icon, both trees | PNG 1024 × 1024, 33,568 bytes |
| SWI-Prolog policy acceptance | 39 PASS, 0 FAIL (`P3-swipl-policy.txt`) |

The validator's marketplace install-line advice remains, unchanged from D10. It is advice, not a
warning, and there is no `marketplace.json`.

### Checksums (SHA-256)

```
1b607c7f2f23c89f89ba379c6c850b5663356142868af1786b12becdc73a9d37  latchguard-0.2.0.tar.gz
95c8e1421bcbd3d79e82b1df384e5bcc5fc1a427cd64d0e0dcffe8e63dd4e0c2  latchguard-0.2.0.files.sha256
```

Both values come from the build at `7fffda1` and are written into `dist/`. The archive checksum is
also in `d11-evidence/P1-distribution.txt`. The tarball is reproducible from that commit with
`tools/make-distribution.sh`.

## 7. Documentation inconsistencies corrected

| File | Before | After |
|---|---|---|
| `latchguard-swipl/README.md` | "four fail-closed invalid policy shapes" | "five"; `compare.py` has malformed, duplicate-key, oversize, array-policy and directory |
| `RELEASE-NOTES-v0.2.0.md` | "5 invalid policy shapes", unnamed | names all five |
| `D10-REPORT.md` | flat host list presented as current | keeps the D10 text, with a note that D11-A replaced it with the register |
| `README.md`, `latchguard/README.md`, `latchguard-swipl/README.md` | committed `policy.json` not identified | named as the example policy |
| `RELEASE-NOTES-v0.2.0.md` | no deployment distinction, no distribution note | both added |

The comparison suite itself was not changed. It has 52 hook cases and 5 invalid policy shapes,
confirmed by importing `hook_cases()` and by reading the `faults` table. Earlier reports that say
"4 policy faults" (D07-A) or "41 SWI policy cases" (D07-B) are historical records and stay as
written; D10 already records the 41 → 39 correction.

## 8. Proposed publication procedure

Nothing here has run. Each step needs Anja's explicit authorization first.

1. **Freeze.** Set `RELEASE-NOTES-v0.2.0.md` status to published, and take the D11 candidate as the
   release commit. No further changes on the branch.
2. **Verify at the release commit.** `claude plugin validate .` in both trees; `cargo test --locked
   --workspace` (31); `python3 tests/policy_acceptance.py` (39); `python3 tests/host_acceptance.py`
   in both trees (20 + 20); `python3 tests/timeout_cleanup.py` in both trees; `python3
   tests/compare.py ../latchguard` (52 events × 4 pairings, 5 faults); `python3
   tests/demonstration.py` in both trees.
3. **Build the distribution** with `tools/make-distribution.sh` at that commit. Record the SHA-256
   of the tarball and of the file list in the publication record.
4. **Merge** `tally/v0.2-command-policy` into `main` with a merge commit, only on authorization.
5. **Tag** the merge commit `v0.2.0` as an annotated tag, signed if a key is available.
6. **Publish** a GitHub release from the tag. Attach `latchguard-0.2.0.tar.gz`, its `.sha256` and
   the file list. Use the release notes without the "proposed" status line.
7. **Confirm after upload.** Download the attached archive, compare its SHA-256 with step 3, and
   check the unpacked file list against `dist/latchguard-0.2.0.files.sha256`.
8. **Do not submit to a marketplace.** The release has no `marketplace.json`; installation stays
   `claude --plugin-dir` from source until a separate decision adds marketplace metadata.
9. **Rollback.** If a defect appears, mark the release as a pre-release or delete it and the tag.
   The Git history and the historical zips stay in the repository either way.

## 9. Limitations

- No host other than Claude Code 2.1.332 on Linux is tested. The register is a plan.
- The distribution excludes the two historical zips, so a reader of the tarball alone cannot open
  them. They remain in the repository, and the release notes say so.
- `tools/make-distribution.sh` needs `git`, `tar`, `gzip` and `sha256sum`. It does not check a
  signature and does not sign.
- The validator's install-line advice stays until a marketplace exists.
- No merge, tag, release, marketplace submission or push to `main` was performed.
