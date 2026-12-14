# Compatibility register

Status: **roadmap, not a list of working integrations**. Only Claude Code 2.1.332 on Linux is
tested. No other host has an adapter in this release candidate.

## Tiers

| Tier | Hosts |
|---|---|
| I | Goose, Codex, Claude Code, Hermes, OpenClaw |
| II | Pi, OpenCode, Kilo Code, Cline |
| III | GitHub Copilot, Cursor, Kiro, Droid, Antigravity |
| IV | OpenHands, Freebuff |
| V | Gemini CLI, Qwen Code, Kimi Code, Mistral Vibe, Grok Build |
| VI | Grokbot, Roo Code, Crush, Amp, Junie, Aider |

The tier sets priority for work and resources. It is not a rigid implementation order. A host can
move to another tier when new information about its extension points arrives, and a lower tier can
be done first when it is cheap or when a user needs it.

## What "tested" means

`Claude Code 2.1.332 on Linux` is the only tested host. On that host the plugin's `PreToolUse` hook
runs, the private service answers over stdio, the session-start notice prints, and the host
acceptance suite passes 20 of 20 cases in both the Rust and the SWI-Prolog trees.

Every other host in this register is untested. No adapter exists. There is no guarantee that the
plugin loads, that a hook fires, or that the policy format means anything to the host.

## What a host must provide

A host enters the register only when it can support the same guarantee. For each host the work is
to find and use:

- a pre-execution interception point for tool calls, before the command runs;
- the decoded tool name and the exact command string, in a stable form;
- a failure mode that blocks the request when the gate answers with an error, a denial or no
  answer at all;
- a session-start channel for the capability notice.

A host without a blocking interception point cannot enforce the gate. For such a host the honest
answer is a documented limit, not a partial adapter.

## The invariant

The behavior must stay the same on every host:

- Nothing is authorized unless the policy lists it.
- An unavailable, malformed or ambiguous policy with an active hook blocks the request.
- A permit is the ordinary no-op decision, so the host still applies its own permissions.
- The session-start notice lists every authorized command. A denial quotes up to eight entries and
  counts the rest.

Only the first tested host carries evidence today. Later hosts need their own acceptance evidence
before this register marks them as supported.
