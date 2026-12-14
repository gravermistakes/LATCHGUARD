# Trusted boundary

LATCHGUARD enforces operator-defined capability boundaries at the point of tool invocation. Its
current implementation does not impose additional runtime restrictions on authorized processes.
Process isolation remains the responsibility of the host execution environment.

## Capability boundary and runtime isolation

These are separate concerns:

| | Capability boundary | Runtime isolation |
|---|---|---|
| Question | May this exact request proceed? | What can the started process reach? |
| Owner | Latchguard | Host execution environment |
| Mechanism | Literal comparison with the validated operator policy | OS users, permissions, containers, namespaces, sandboxes |
| Lifetime | One decision per tool invocation | The whole lifetime of the process |
| Result | Permit (`{}`, the ordinary no-op) or denial | Not provided by Latchguard |

A permit means only that the request matches a listed command. The host still applies its own
permission rules, and the command then runs with the rights of the account that started it: the
same files, network and environment as any other process of that account. Latchguard adds no
namespace, container, seccomp filter, resource limit or privilege drop. If the
environment needs those, it must provide them.

## Required trusted inputs

The guarantee holds only while every input below stays out of the agent's reach. The requirement
is effective access control, not merely operator ownership: a policy file owned by the operator
but writable by the agent's account, group or process is not trusted.

| Input | Requirement |
|---|---|
| Policy file | Operator-controlled regular file at the installation root, at most 64 KiB, exactly the documented shape. No write, replace, rename or delete right for the agent's effective identity, including group and ACL grants. |
| Plugin files | Hook and service binaries, or the launchers and Prolog sources, come from a trusted installation. The agent cannot write, replace or shadow them, and cannot change the directory that holds them. |
| Host configuration | `hooks/hooks.json`, `.mcp.json` and any host settings that enable the plugin stay under operator control. An agent that can edit them can remove the gate. |
| Executable resolution | The Rust hook starts the `latchguard-mcp` beside itself. The SWI launchers run `swipl` from `PATH`. Both need a trusted layout and a `PATH` the agent cannot influence. |
| Execution environment | The environment the host passes to the hook, including `PATH`, `HOME`, locale and loader settings, is operator-controlled. The service runs with the operator's own user rights. |

A modified policy, binary, manifest, launcher or environment can authorize anything. Latchguard
cannot detect that from inside the same trust domain, and effective access control is the only
thing that prevents it.

## Revocation

The policy is re-read and fully validated for every decision, so a change applies to every
subsequent authorization decision. Revocation is not retroactive. A process that was already
authorized keeps running with its existing rights, because Latchguard starts nothing, tracks
nothing and holds no handle on an authorized command. To stop work already in progress, the
operator must use the host or operating system: stop the process, or remove the permission that
lets it act.

The same rule applies to the gate itself. Removing the plugin, its policy or a binary stops
future decisions; it does not reach into the environment where a command is already running.

## What the validation does guarantee

- The policy is re-read and fully validated for every decision, from the installation root.
- A document that is not a JSON object is rejected, including a positional array such as
  `[1, ["pwd"]]`.
- A repeated key, unknown key, missing key, wrong type, unsupported entry or size violation
  makes the whole policy invalid. Nothing is authorized and the hook blocks.
- Only a regular policy file is read. Directories, FIFOs and devices are rejected.
- The decoded tool name and command string are compared literally. There is no shell parsing,
  no expansion and no execution by the service.
- A hook event over 1 MiB is rejected as a whole. A truncated event is never parsed.
- The session-start notice lists the complete authorized list, or states that authorization is
  unavailable. A denial quotes up to eight entries and adds a count for the rest.

## What it does not cover

- No runtime restriction on an authorized process. No sandbox, container, namespace, seccomp
  filter, resource limit or privilege drop.
- No interception outside this hook: other tools, other MCP servers, direct file access, host
  features that do not route through `PreToolUse`, or a human who disables the plugin.
- No protection against a change to any trusted input, including a change made through weak
  permissions rather than a missing owner.
- No retroactive stop of a process that was already authorized.
- No guarantee about what the permitted command itself does. `pwd`, `git status` and
  `printf <token>` are narrow, but the demonstration rests on that narrow catalog.
