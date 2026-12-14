# LATCHGUARD v0.2.0

Status: **released**. Tag `v0.2.0`. Source only; no marketplace release.

## Summary

LATCHGUARD v0.2.0 turns the v0.1 single-command demonstration into an operator-configured
authorization gate. The operator writes `policy.json` with the exact Bash commands that are
authorized. A `PreToolUse` hook asks a private MCP service whether a request matches. Nothing is
authorized unless it is listed, and a broken policy blocks every request.

The gate is implemented twice with the same behavior: Rust (reference) and SWI-Prolog
(comparison build). Both read the policy from the installation root, never from the working
directory, and both re-read and re-validate it for every decision.

## Highlights

- **Operator policy.** `{"version": 1, "allow": [...]}` with up to 64 exact command entries. The
  supported catalog stays narrow: `pwd`, `git status`, `git status --short`, `printf <token>`.
- **Fail closed.** Missing, unreadable, malformed, ambiguous, oversized or unsupported policy
  means no command is authorized. A positional JSON array such as `[1,["pwd"]]` is rejected, and
  a repeated key invalidates the document.
- **Bounded input.** Hook events are rejected above 1 MiB without parsing a truncated prefix.
  Policy reads accept a regular file of at most 64 KiB and stop one byte past the limit.
- **Informative disclosure.** The session-start notice lists every authorized command. A denial
  quotes up to eight entries and counts the rest.
- **Same behavior twice.** Rust and SWI-Prolog pass the same host, policy, timeout and
  cross-language comparison suites.
- **Release packaging.** Plugin manifests now carry author, license and an empty network host
  declaration. Both plugin directories include a 1024 px icon built from the approved emblem.
  `claude plugin validate` reports no warnings for either tree.

## Supported host

Claude Code 2.1.332 on Linux. This is the only tested host.

Planned compatibility targets, **not implemented**: the six tiers in
[COMPATIBILITY.md](COMPATIBILITY.md). Tier order sets priority for future work, not a promised
implementation sequence. No adapter exists for any other host in this release.

## Installation and deployment

The install steps in [README.md](README.md) pin the tag `v0.2.0` and are a demonstration
installation: a checkout, the bundled **example policy** and `claude --plugin-dir`. Do not install
from a later `main` commit and call it v0.2.0. A trusted deployment also needs operator
control of the five inputs in [TRUSTED-BOUNDARY.md](TRUSTED-BOUNDARY.md).

An unavailable policy with an active hook blocks every request. Removing or disabling the whole
plugin removes its enforcement, and then only the host's own permissions remain.

## Security notes

LATCHGUARD enforces capability boundaries at the point of tool invocation. It adds no runtime
restriction to an authorized process: no sandbox, container, namespace, seccomp filter or
privilege drop. Trusted inputs — policy, plugin files, host configuration, executable resolution
and environment — need effective access control. Revocation applies to later decisions, not to a
process already running. See [TRUSTED-BOUNDARY.md](TRUSTED-BOUNDARY.md).

## Verification at this commit

- Rust: `cargo fmt`, `cargo clippy -D warnings`, 31 tests, `cargo build --locked`.
- SWI-Prolog: 39 policy acceptance cases, including notice and file-type cases.
- Host acceptance: 20 cases per tree, including the session-start notice case.
- Timeout cleanup: both hook implementations.
- Cross-language comparison: 52 events × 4 hook/service pairings, 5 invalid policy shapes
  (malformed, duplicate key, oversize, array policy, directory in place of the file).
- `claude plugin validate`: passes with no warnings in both trees.
- Demonstration: `tests/demonstration.py` in both trees, identical transcripts.

Evidence is in `d03-evidence/` through `d09-evidence/`, with the reports `D03` to `D09`.

## Known limitations

- One tested host version, on Linux only. Tier order in the compatibility register is a plan,
  not a result.
- The source distribution leaves out the two historical zip files. They stay in the repository.
- No marketplace metadata is included. Install from source with `claude --plugin-dir`.
- The demonstration uses scripted model responses, so it shows the gate, not model behavior.
- The D05 twelve-second comparison stall was never explained; later studies did not reproduce it.
- Denials disclose the authorized list by design; concealment is not a feature.

## License

Mozilla Public License 2.0. See [LICENSE](LICENSE). Historical v0.1 material is preserved under
`history/v0.1/` and the D03 evidence directories.
