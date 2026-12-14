# Latchguard demonstration

Latchguard is a local gate for Claude Code tool calls. An operator writes `policy.json` with the
exact Bash commands that are authorized. A `PreToolUse` hook asks a private service whether the
request matches that list. A permit is the ordinary no-op decision, so the host still applies its
own permissions. A denial stops the request and states the authorized scope.

This page is the v0.2 release candidate demonstration. One session shows four decisions: a listed
command is permitted, an unlisted command is denied, the policy is revoked mid-session, and a
missing policy blocks the request. It also shows the session-start notice that reaches the model.

The transcript below is the unedited output of `tests/demonstration.py` on the Rust
implementation: Linux, Claude Code 2.1.332, Rust 1.100.0. The SWI-Prolog implementation produced
the same text apart from its header line on SWI-Prolog 9.2.9. The run uses a local scripted
Messages API over loopback with a dummy key, so it uses no external network and no paid inference.

```
Latchguard v0.2 demonstration — Rust implementation

Operator policy (policy.json):
  {"version": 1, "allow": ["pwd", "git status", "git status --short", "printf LATCHGUARD_OK"]}

Session-start notice in the model-facing request:
  Latchguard restricts executable tool calls. Authorized: pwd, git status, git status --short, printf LATCHGUARD_OK. Ask the operator for expanded scope.

1. Bash("printf LATCHGUARD_OK")
   operator policy lists this command
   PERMITTED: host ran the command; output: LATCHGUARD_OK

2. Bash("printf OTHER")
   not in the operator policy
   DENIED: LATCHGUARD: outside authorized scope. Permitted: pwd, git status, git status --short, printf LATCHGUARD_OK.

3. Bash("printf LATCHGUARD_OK")
   operator sets policy to {"version":1,"allow":[]}
   DENIED: LATCHGUARD: outside authorized scope. Permitted: none.

4. Bash("printf LATCHGUARD_OK")
   operator removes policy.json
   BLOCKED: LATCHGUARD: authorization unavailable. The operator policy could not be read, parsed or validated. No command is authorized.

```

## What each line shows

1. **Authorized command.** The command is on the list, the gate permits it, and the host runs it.
2. **Unauthorized command.** A different `printf` token is not on the list. The denial names the
   commands that are authorized, so the agent does not have to guess.
3. **Revocation within one session.** The operator empties the list. The next request is denied,
   because the policy is re-read and fully validated for every decision. Revocation applies to
   later decisions, not to a process that is already running.
4. **Policy unavailable.** The file is removed. A missing policy is not an empty policy: the
   request is blocked with the unavailable message and no command is authorized.

The session-start notice is read from the model-facing API request by the fixture, not copied
from the script's own output. It lists the commands of the validated policy.

## Reproduce

Requirements: Linux, Python 3.9+, the built Rust binaries, and Claude Code 2.1.332 on `PATH`.

```sh
cd latchguard
cargo build --locked --workspace
python3 tests/demonstration.py
```

For the SWI-Prolog implementation (needs `swipl` 9.2.9 on `PATH`):

```sh
cd latchguard-swipl
python3 tests/demonstration.py
```

Both scripts exit non-zero if any step differs: the notice is missing from the request, a listed
command is not permitted, an unlisted command is not denied, revocation does not take effect, or
a missing policy is not blocked. The fixture sets `ANTHROPIC_BASE_URL` to a local server and uses
a dummy key, so no inference is purchased.

The same scenario is part of the host acceptance suites:

```sh
python3 tests/host_acceptance.py   # 20 cases: policy, session-notice, policy-reload, policy-missing, ...
```

## What this does not show

Latchguard enforces operator-defined capability boundaries at the point of tool invocation. It
does not isolate the process that runs an authorized command. No sandbox, container, resource
limit or privilege drop is added. Trusted inputs need effective access control, and a policy
change does not stop work that is already running. See [TRUSTED-BOUNDARY.md](TRUSTED-BOUNDARY.md).

The demonstration also does not cover tools outside this hook, a host that ignores the hook, or a
policy file the agent can write.
