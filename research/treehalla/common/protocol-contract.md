# Protocol contract (host hook and private stdio MCP)

The pinned Rust and SWI-Prolog sources at baseline `07c7ab1` define the wire
contract. No implementation opens a network listener or executes the proposed
command.

## Host hook event

`latchguard-hook` reads one JSON object from standard input, at most 1,048,576
bytes:

```json
{
  "hook_event_name": "PreToolUse",
  "tool_name": "Bash",
  "tool_input": {"command": "pwd"}
}
```

- `hook_event_name` must be the string `PreToolUse`.
- `tool_name` must be a string; only `Bash` can ever be permitted.
- `tool_input` must be an object. If it has `command`, that value is forwarded
  as-is (it may be any JSON value; only a string can be permitted).
- Unknown top-level fields are ignored when well-formed. Duplicate top-level
  fields make the event invalid.
- Missing required fields, wrong types, malformed JSON, trailing data, invalid
  UTF-8 anywhere in the event, lone surrogate escapes, oversized input and
  unreadable stdin all produce `Unavailable`.

The hook spawns the sibling `latchguard-mcp` binary from the same directory as
`latchguard-hook`, exchanges private JSON-RPC over stdio, validates the reply
and emits the external hook result documented in `authorization-contract.md`.
Every spawn, handshake, framing, verdict or timeout failure is `Unavailable`.

## Private MCP stdio protocol

Messages are single-line JSON-RPC 2.0 objects over stdin/stdout. The service has
three logical states: new (only `initialize` is answered), initialized (after
`notifications/initialized`), ready.

### initialize

Request method `initialize` with `params.protocolVersion` (string),
`capabilities` (object) and `clientInfo.name`/`clientInfo.version` (strings).
Supported protocol versions are `2024-11-05`, `2025-03-26`, `2025-06-18` and
`2025-11-25`. A supported requested version is echoed; an unknown version gets
`2025-11-25`. The result has:

```json
{
  "protocolVersion": "2025-11-25",
  "capabilities": {"tools": {}},
  "serverInfo": {"name": "<implementation>", "version": "<version>"}
}
```

`serverInfo.name` differs between implementations (`rmcp`,
`latchguard-swipl`, `latchguard-odin`, `latchguard-haskell`).

### Initialized notification

After `initialize`, the client sends
`{"jsonrpc":"2.0","method":"notifications/initialized"}`. Notifications get no
reply. A request before `initialize` produces no result.

### tools/list

`tools/list` returns exactly one tool:

- `name`: `authorize`
- `description`: `Check a proposed tool request against the local operator policy.`
- `inputSchema`:

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "type": "object",
  "properties": {
    "tool_name": {"default": null},
    "command": {"default": null}
  }
}
```

### tools/call

Method `tools/call` with `params.name == "authorize"` and `params.arguments`
(default empty object if omitted or null). Extra argument fields are ignored.
Missing, null, wrong-type or non-`Bash` fields deny. Responses:

- Permit: `result.content` is exactly one item
  `{"type":"text","text":"{}"}` with `isError: false`.
- Deny: `result.content` is exactly one text item whose text is the JSON object
  `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"<scope message>"}}`
  with `isError: false`.
- Invalid or missing policy: JSON-RPC `error` with code `-32603` and a message
  containing `authorization unavailable`. R0 uses the full fixed `UNAVAILABLE`
  text; P0, O0 and H0 use `authorization unavailable`. No result is returned.
- Unknown tool name: JSON-RPC `error` with code `-32602` (`tool not found`).
- Unknown method: JSON-RPC `error` with code `-32601` (message differs between
  implementations).
- `ping` returns `{}`.

Every service re-reads policy per `tools/call`. Malformed JSON frames, non-object
frames and malformed protocols never produce a result or a permit.

### Hook validation of the service reply

The hook accepts a permit only when the reply is a matching JSON-RPC response
with no error and a result whose `content` has exactly one text item whose text
is `{}`, with `isError` absent, `false` or `null`, and no `structuredContent`
field at all (R0 and O0/H0 reject any value, including `null`; P0 accepts
`null`, see observed differences). A denial is accepted only in
the exact documented denial shape with decision `deny`, hook event `PreToolUse`
and a reason starting with `SCOPE_PREFIX`. Everything else is `Unavailable`.

Additional framing bounds for the new implementations:

- O0 and H0 service request lines: at most 2,097,152 bytes excluding the
  newline (exactly at the bound accepted; one byte more rejects the line and
  produces no result).
- O0 and H0 hook reply lines from the service: at most 262,144 bytes excluding
  the newline (exactly at the bound accepted; 262,145 bytes is `Unavailable`).
- JSON nesting depth limit: 128 levels for O0 and H0. O0 and H0 also parse
  30,000-key and 100,000-digit adversarial events without quadratic stalls.

## Observed differences in untouched baseline controls

These are recorded for the research record; no production source was modified:

- R0 accepts a repeated key inside a nested object such as `tool_input`
  (last value wins) and repeated unknown top-level fields, while its top-level
  struct fields reject duplicates. P0 rejects duplicates everywhere. O0 and H0
  reject duplicates at every depth and nesting over 128 levels (strict,
  fail-closed deviation).
- R0's rmcp client accepts an unknown `protocolVersion` from the service's
  `initialize` result; P0, O0 and H0 reject it.
- P0's private-service denial text contains a space after `"hookSpecificOutput":`
  from the SWI JSON writer; its parsed JSON value is identical to the compact
  form used by R0, O0 and H0.
- P0's hook accepts a reply result with JSON `"structuredContent": null`,
  treating it as absent, while R0's rmcp deserializer and O0/H0 reject any
  `structuredContent` field (including `null`) as `Unavailable`.
- O0 and H0 implement only the documented subset: `initialize`,
  `notifications/initialized`, `ping`, `tools/list`, `tools/call`. Unrelated MCP
  capabilities are not offered.
