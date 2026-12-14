# Trusted boundary

Latchguard authorizes commands. It does not contain them.

The policy decides which exact Bash requests may proceed. A permit is the ordinary no-op
decision (`{}`), so the host still applies its own permission rules. Command authorization is a
decision about one request. Containment is control of what a process can reach after it starts.
Latchguard does not provide containment.

## Required trusted inputs

The guarantee holds only while all of these stay trusted. If any is writable or replaceable by
the agent, the policy can be changed or bypassed, and the decision means nothing.

| Input | Requirement |
|---|---|
| Policy file | Operator-owned regular file at the installation root. Not writable by the agent. At most 64 KiB, exactly the documented shape. |
| Plugin files | Both hook and service binaries (or launchers and Prolog sources) come from a trusted installation. Their directories are not agent-writable. |
| Host configuration | `hooks/hooks.json`, `.mcp.json` and any host settings that enable the plugin are operator-controlled. An agent that can change them can remove the hook. |
| Executable resolution | The Rust hook starts the `latchguard-mcp` beside itself. The SWI launchers run `swipl` from `PATH`. A trusted `PATH` and installation layout are required. |
| Execution environment | The environment the host passes to the hook, including `PATH`, `HOME`, locale and loader settings, is trusted. The service runs with the operator's own user rights. |

A modified policy, binary, manifest, launcher or environment can authorize anything. Latchguard
cannot detect that from inside the same trust domain.

## What the validation does guarantee

- The policy is re-read and fully validated for every decision, from the installation root.
- A repeated key, unknown key, missing key, wrong type, unsupported entry or size violation
  makes the whole policy invalid. Nothing is authorized and the hook blocks.
- Only a regular policy file is read. Directories, FIFOs and devices are rejected.
- The decoded tool name and command string are compared literally. There is no shell parsing,
  no expansion and no execution by the service.
- A hook event over 1 MiB is rejected as a whole. A truncated event is never parsed.

## What it does not cover

- No OS sandbox, container, seccomp filter or namespace. A permitted command runs with the
  operator's file and network permissions.
- No interception outside this hook: other tools, other MCP servers, direct file access, host
  features that do not route through `PreToolUse`, or a human who disables the plugin.
- No protection against a malicious or careless change to any trusted input above.
- No guarantee about what the permitted command itself does. `pwd`, `git status` and
  `printf <token>` are narrow, but the demonstration rests on that narrow catalog.
