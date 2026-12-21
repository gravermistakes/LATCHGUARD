# X1 — Odin enforcement with XSB 5.1.0 in an isolated process

X1 keeps all protocol, JSON/UTF-8 validation, policy loading and command
catalog checks in the Odin service (shared `odin/core` and `odin/protocol`
packages). The authorization predicate runs in a separate `xsb` process.
The hook is the unchanged O0 hook.

## Files

- `prolog/policy.pl` — fixed trusted XSB predicate `latchguard_main/1`.
- Built binaries (ignored by git): `bin/latchguard-hook`, `bin/latchguard-mcp`.

Build from `research/treehalla/odin` with:

```sh
odin build hook -out:../configs/X1/bin/latchguard-hook -o:speed
odin build engines/x1 -out:../configs/X1/bin/latchguard-mcp -o:speed
```

## Engine interface

- **initialize(trusted_engine_configuration):** for each authorization request
  the service creates a private temp directory, copies the trusted
  `<install root>/prolog/policy.pl` into it, writes the request term, and
  spawns `xsb --nobanner --quietload --noprompt -e "consult('policy.pl'),
  latchguard_main('request.pl')."` with that directory as the working
  directory. The plugin root is resolved from `/proc/self/exe`, never the
  current working directory. Running the copied program keeps any XSB
  `.xwam` compile artifact inside the temp directory; the plugin root stays
  read-only.
- **authorize(validated_policy, validated_request):** the service serializes
  the policy allow list and the candidate command as a single Prolog term of
  integer UTF-8 byte codes:
  `request(CmdBytes, [AllowedBytes, ...]).` Only digits, commas, brackets and
  fixed punctuation are emitted. Untrusted text never becomes XSB source.
  The fixed predicate validates the shape and compares byte lists with exact
  identity (`==`) after a deterministic cut.
- **reset_or_discard_request_state():** each request has its own process and
  temp directory; both are removed/terminated and reaped before returning.
  No policy facts or tabled state persist across requests.
- **shutdown():** the service kills and reaps the XSB child on timeout or
  error and removes the temp directory. The hook's eight-second deadline can
  also kill the service process.

XSB prints exactly one marker line: `latchguard_x1_permit`,
`latchguard_x1_deny` or `latchguard_x1_unavailable`. The service accepts a
permit or deny only with exit status 0 and an exact marker match; any other
output, exit status, spawn failure or five-second engine timeout is
`authorization unavailable` (`-32603`), never a permit.

Commands longer than 128 bytes are denied without starting XSB because no
valid policy entry can match them. XSB stderr is discarded; stdout is bounded
to 4096 bytes. The XSB process runs in a private temp directory so it cannot
write compile artifacts into the plugin root or the caller's directory.
