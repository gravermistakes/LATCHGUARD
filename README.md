![LATCHGUARD](brand/latchguard_side_by_side_stacked_wordmark.png)

LATCHGUARD is a local authorization gate for AI coding agents. It checks each Bash request
against an allow list that the operator writes, before the host runs the command. Nothing is
authorized unless it is listed. A denied request is stopped and the agent is told which commands
are authorized.

The policy is a small JSON file. The gate reads and validates it again for every decision, so a
change takes effect at once. If the policy is missing, unreadable, ambiguous or malformed, the
gate blocks the request and says that authorization is unavailable. A permit is the ordinary
no-op decision, so the host still applies its own permissions.

Status: **v0.2.0 release candidate**. Source only; no marketplace release has been published.

## Supported host

**Claude Code 2.1.332 on Linux is the only host tested.** It runs the plugin's `PreToolUse` hook
and the private service over stdio.

These hosts are **planned compatibility targets, not implemented integrations**:

OpenClaw, OpenCode, OpenHands, Codex, Antigravity, Gemini CLI, Kilo Code, Freebuff, Hermes.

There is no adapter for them in this release candidate. Do not expect the plugin to load, and do
not treat the policy format as a standard they already honor.

## Install (from source)

The Rust implementation is the reference. Requirements: Rust 1.100.0, Claude Code 2.1.332, Linux.

```sh
git clone https://github.com/gravermistakes/LATCHGUARD.git
cd LATCHGUARD/latchguard
cargo build --locked --workspace
claude plugin validate .
claude --plugin-dir "$PWD"
```

The SWI-Prolog implementation is a behavior-compatible comparison build. It needs SWI-Prolog 9.2.9
with the `process`, `time` and `http/json` libraries (Debian package `swi-prolog-nox`).

```sh
cd LATCHGUARD/latchguard-swipl
claude --plugin-dir "$PWD"
```

Write `policy.json` at the plugin root before you start a session. The file must be a regular file
that the agent cannot write.

## Example policy

```json
{
  "version": 1,
  "allow": ["pwd", "git status", "git status --short", "printf LATCHGUARD_OK"]
}
```

- `version` must be the integer `1`. The object must have exactly `version` and `allow`.
- `allow` holds exact command strings: at most 64 entries, each at most 128 bytes, no duplicates.
- Supported literal forms: `pwd`, `git status`, `git status --short`, and `printf <token>`, where
  `<token>` is one or more ASCII letters, digits or underscores.
- Any other entry invalidates the whole policy. There is no partial grant and no fallback.
- A repeated key, an array instead of an object, or an oversized file is invalid.

The session-start notice lists every authorized command. A denial quotes up to eight entries and
adds a count for the rest, for example `(+2 more)`.

## Demonstration

[DEMONSTRATION.md](DEMONSTRATION.md) shows one session with four decisions: a listed command is
permitted, an unlisted command is denied, the operator revokes the policy mid-session, and a
missing policy blocks the request. It also shows the session-start notice as the model receives
it. The transcript is the real output of `tests/demonstration.py`, which uses a local scripted API
and needs no network or paid inference.

## Trusted boundary

LATCHGUARD enforces capability boundaries at the point of tool invocation. It does not isolate the
process that runs an authorized command, and it does not replace host permissions or an OS
sandbox. Trusted inputs need effective access control, and a policy change does not stop a process
that is already running. See [TRUSTED-BOUNDARY.md](TRUSTED-BOUNDARY.md).

## Repository

| Path | Contents |
|---|---|
| `latchguard/` | Rust implementation, reference build |
| `latchguard-swipl/` | SWI-Prolog implementation with the same behavior |
| `brand/` | Approved identity assets and their provenance notes |
| `history/v0.1/` | Archived v0.1 evidence, kept as provenance |
| `DEMONSTRATION.md` | Release-candidate transcript and reproduction steps |
| `D0*-REPORT.md`, `d0*-evidence/` | Milestone reports and their evidence logs |
| `LICENSE` | Mozilla Public License 2.0 |

## License

Mozilla Public License 2.0. See [LICENSE](LICENSE). The brand assets in `brand/` were made for
this project and are covered by the same license; `brand/ASSET-NOTES.md` records their provenance.
