# D10 — Public v0.2.0 release candidate

| Field | Value |
|---|---|
| Deliverable ID | D10 |
| Collaborator | Tally |
| Status | Release candidate prepared; not merged, not published |
| Branch | `tally/v0.2-command-policy` |
| Baseline | `c0f3a95` |
| Release-content commit | `fa3d22e` |
| Final release-candidate commit | this commit (adds this report and `d10-evidence/`) |
| License | Mozilla Public License 2.0, unchanged since `b98b7df` |
| Inference cost | none |

## 1. Root README

New `README.md` holds the proposition (a local, deny-by-default authorization gate), the tested
host, installation from source for both implementations, the example policy, the disclosure rules,
the demonstration link, the repository map and the license. It carries the approved horizontal
lockup from `brand/`.

It states plainly that Claude Code 2.1.332 on Linux is the only tested host, and lists these as
planned compatibility targets, not implemented integrations: OpenClaw, OpenCode, OpenHands, Codex,
Antigravity, Gemini CLI, Kilo Code, Freebuff, Hermes. No adapter exists for them.

> D11-A replaced this flat list with the six-tier register in `COMPATIBILITY.md`. The paragraph
> above records the D10 text; it is no longer the current host list.

## 2. Branding

Extracted `brand/` from `LATCHGUARD-FREEBUFF-HANDOFF.zip` without changes: emblem master, wordmark,
horizontal lockup, favicons, icon set and `ASSET-NOTES.md`.

Plugin icon: `.claude-plugin/icon.png` in both trees, 1024 × 1024, 33,568 bytes. It is the approved
favicon SVG rendered at 1024 px with a centred square viewBox. The background stays the asset's own
black. No new artwork was drawn.

## 3. Packaging warnings resolved

| Warning before | Resolution |
|---|---|
| `author`: no author information | `"author": {"name": "gravermistakes"}` in both manifests |
| `.claude-plugin/plugin.json icon`: `ICON_MISSING` | 1024 px `icon.png` in both plugin folders |
| `Hosts not declared` | `"network": {"hosts": []}` — the plugin opens no outbound connection |
| license not declared | `"license": "MPL-2.0"` in both manifests |

`claude plugin validate .` now prints **no warnings** for either tree:
`✔ These checks found nothing to report` / `✔ Validation passed`.

One validator *advice* remains, and it is not a warning: add a marketplace install line. This
repository has no `marketplace.json`, and publication is not authorised, so the README documents
`claude --plugin-dir` instead. That advice will return whenever a marketplace is added.

## 4. Trusted-boundary correction

`TRUSTED-BOUNDARY.md` now says the session-start notice lists the **complete** authorized list, and
that a denial quotes **up to eight** entries and adds a count for the rest. The two sub-READMEs and
the root README use the same wording. No message or format changed in code.

## 5. Release-content checks

Evidence: `d10-evidence/P1-packaging.txt`.

- `git archive` of the release commit: 141 entries, 4,638,720 bytes.
- Forbidden paths (`target/`, `node_modules/`, `__pycache__/`, `*.pyc`, `.env`, credentials, keys):
  none. The only build directories on disk, `latchguard/target/` and
  `latchguard-swipl/tests/__pycache__/`, are ignored and are not in the archive.
- Secret scan of tracked files: the only key-shaped strings are the literal
  `ANTHROPIC_API_KEY="local-fixture"` used by the offline fixtures.
- Largest entries are the two historical archives, 3.5 MB and 236 KB. They are kept on purpose as
  provenance.
- `LICENSE` is untouched (last changed in the initial commit).

## 6. Verification at the release commit

| Check | Result | Evidence |
|---|---|---|
| `claude plugin validate` (both trees) | no warnings | `P1-packaging.txt` |
| Rust unit and integration tests | 31 pass | `P1-packaging.txt` (test output), D09 `F1` |
| SWI policy acceptance | 39 pass | `P4-swipl-policy.txt` |
| Host acceptance, Rust tree | 20/20 | `P2-host-rust.txt` |
| Host acceptance, SWI tree | 20/20 | `P3-host-swipl.txt` |

Note on counts: earlier reports said "41 SWI policy cases". That figure included two timeout-check
lines that the D09 run captured in the same log. The policy suite itself has 39 cases. The release
notes use 39.

## 7. Proposed release notes

`RELEASE-NOTES-v0.2.0.md` is ready, marked **proposed, not published**. It covers the summary,
highlights, supported host and planned targets, security notes, verification, known limitations and
license. Publication needs Anja's authorisation.

## 8. Limitations

- No `marketplace.json`, so one-step marketplace installation is not offered and the validator's
  install-line advice stays.
- The icon is a raster of the approved SVG, padded to a square with the asset's black background.
  A designer may prefer a dedicated square crop.
- Branding assets are included as supplied; `ASSET-NOTES.md` warns that the emblem and favicon are
  traces of earlier raster images and that the wordmark includes a black backdrop.
- Planned compatibility targets are untested by definition; the README says so.
- The release archive includes the 3.5 MB v0.1 source archive. A lighter release tarball would
  exclude it, at the cost of provenance.
- No merge, tag, push of a release branch or publication was performed.
