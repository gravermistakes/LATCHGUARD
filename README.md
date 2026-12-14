![LATCHGUARD](brand/latchguard_side_by_side_stacked_wordmark.png)

LATCHGUARD is a local authorization gate for AI coding agents. It checks each Bash request
against an allow list that the operator writes, before the host runs the command. Nothing is
authorized unless it is listed. A denied request is stopped and the agent is told which commands
are authorized.

The policy is a small JSON file. The gate reads and validates it again for every decision, so a
change takes effect at once. If the policy is missing, unreadable, ambiguous or malformed, the
gate blocks the request and says that authorization is unavailable. A permit is the ordinary
no-op decision, so the host still applies its own permissions.

Status: **v0.2.0**. Source only; no marketplace release has been published. The release tag is
[`v0.2.0`](https://github.com/gravermistakes/LATCHGUARD/releases/tag/v0.2.0).

## Supported host

**Claude Code 2.1.332 on Linux is the only host tested.** It runs the plugin's `PreToolUse` hook
and the private service over stdio.

Every other host is a **planned compatibility target, not an implemented integration**. The
[compatibility register](COMPATIBILITY.md) sorts them into six tiers. The tier sets the priority
for future work and resources. It is not a rigid implementation order, and it is not a promise
that a host will work. No adapter exists for any of them in this release candidate: do not expect
the plugin to load, and do not treat the policy format as a standard those hosts already honor.

## Install (from source)

The Rust implementation is the reference. Requirements: Rust 1.100.0, Claude Code 2.1.332, Linux.

These steps pin the release tag, so they give the source that `v0.2.0` names. The `main` branch can
move ahead of the release after this page changes.

```sh
git clone --branch v0.2.0 --depth 1 https://github.com/gravermistakes/LATCHGUARD.git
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

The `policy.json` committed at each plugin root is an **example policy**. It authorizes the four
demonstration commands, and it prepares the tests. Replace it with the commands your own task needs
before you start a session. The file must be a regular file that the agent cannot write.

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

## Demonstration installation and trusted deployment

The commands above are a **demonstration installation**: a checkout, the example policy, and
`claude --plugin-dir`. The test suites use the same shape with disposable plugin copies. This is
enough to watch the gate work. It is not a trusted deployment.

A **trusted deployment** also needs operator control of the five inputs that
[TRUSTED-BOUNDARY.md](TRUSTED-BOUNDARY.md) lists: the policy file, the plugin files, the host
configuration, executable resolution, and the environment the host passes to the hook. Effective
access control makes an input trusted. Ownership alone does not.

Two failure modes are different, and only one of them leaves the gate in place:

| What changed | Result |
|---|---|
| The plugin stays active, but the policy is missing, unreadable, malformed or unsupported | The hook is active, so every request is blocked with `LATCHGUARD: authorization unavailable.` |
| The operator removes or disables the whole plugin | Its hook no longer runs, so the plugin enforces nothing. Only the host's own permissions remain. |

The second row is not a bypass of the gate. It is the gate not running. If the boundary must hold,
keep the plugin enabled, keep the hook active, and protect the files and settings that start it.

## Trusted boundary

LATCHGUARD enforces capability boundaries at the point of tool invocation. It does not isolate the
process that runs an authorized command, and it does not replace host permissions or an OS
sandbox. Trusted inputs need effective access control, and a policy change does not stop a process
that is already running. See [TRUSTED-BOUNDARY.md](TRUSTED-BOUNDARY.md).

## Source distribution

The repository keeps every historical input: the two handoff zip files, `history/v0.1/` and the
milestone evidence. The **source distribution** is smaller and leaves out the two zip files only:

```sh
tools/make-distribution.sh          # writes dist/latchguard-0.2.0.tar.gz and its .sha256
tar -tzf dist/latchguard-0.2.0.tar.gz
```

The archive is built from the current commit with `git archive`, so it holds tracked files only:
no build output, no `target/`, no caches. The checksum file names the SHA-256 of the archive, and
the per-file list lets you compare every unpacked file. The script stops if `git archive` fails,
so it never writes a partial archive. Provenance stays in the repository. To rebuild the published
bytes, check out the tag first:

```sh
git checkout v0.2.0
tools/make-distribution.sh
sha256sum -c dist/latchguard-0.2.0.tar.gz.sha256
```

## Repository

| Path | Contents |
|---|---|
| `latchguard/` | Rust implementation, reference build |
| `latchguard-swipl/` | SWI-Prolog implementation with the same behavior |
| `COMPATIBILITY.md` | Host roadmap in six tiers, and the properties a host must provide |
| `brand/` | Approved identity assets and their provenance notes |
| `history/v0.1/` | Archived v0.1 evidence, kept as provenance |
| `DEMONSTRATION.md` | Release-candidate transcript and reproduction steps |
| `D0*-REPORT.md`, `d0*-evidence/` | Milestone reports and their evidence logs |
| `tools/` | Distribution script; it changes nothing in the source tree |
| `LICENSE` | Mozilla Public License 2.0 |

## License

Mozilla Public License 2.0. See [LICENSE](LICENSE). The brand assets in `brand/` were made for
this project and are covered by the same license; `brand/ASSET-NOTES.md` records their provenance.
