# Latchguard v0.1 in SWI-Prolog

This standalone Linux Claude Code plugin reproduces the attached v0.1 demonstration. The PreToolUse hook opens a private stdio MCP service for each host event. The policy in `prolog/mcp.pl` admits only the decoded strings `Bash` and `printf LATCHGUARD_OK`. The service returns a verdict. The host retains its ordinary permission checks and executes eligible requests. Both executable entry points use SWI-Prolog. The shell launchers pass fixed arguments and never evaluate event content.

## Run

Use a trusted SWI-Prolog installation on PATH with the process, time and HTTP/JSON libraries (Debian package swi-prolog-nox). Extract the zip with Unix executable permissions and enter latchguard-swipl. Start Claude Code with `claude --plugin-dir "$PWD"`. To exercise the hook directly:

```sh
echo '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"printf LATCHGUARD_OK"}}' | bin/latchguard-hook
```

A permit prints `{}` and exits 0. A policy denial exits 2 with the scope reminder on stderr. Missing or invalid authorization exits 2 with the unavailable reminder. The hook consult deadline is eight seconds, with the plugin host timeout set to fifteen. A cleanup handler kills and reaps the private child. The hook forwards the tool name and, when present, the command. The trusted installation, environment, PATH, and host's routing of tool calls form part of this demo's assumptions.

## Comparison

Reference archive SHA-256: b8580a51505161d14e603406553226205709548f33bac3966fe0affd1759f539. Compared the two Linux x86-64 executables shipped in that archive with SWI-Prolog 9.2.9. Both ran on Linux x86-64 with glibc 2.41. The Rust build was used as delivered.

* **Real host.** Claude Code 2.1.332 passed all 14 scenarios for each implementation with scripted Messages API responses over loopback. Coverage includes normal host permission prompts, denied calls and side effects, a disappearing service, missing hook, malformed verdicts, disconnect, crash and timeout. See the per-case logs in tests.
* **Child lifetime.** Both hooks passed the Linux PID-based timeout regression. It checks that the service started and was no longer running after the hook blocked the request.
* **Interoperability.** All four hook/service pairings ran 36 events each, checking exit status, stdout and stderr. The two hooks agreed on 35. For an exact allowed call with an invalid UTF-8 byte inside an unused top-level metadata value, the Rust hook returned a permit, while SWI rejected the input as unavailable. The SWI hook validates the entire event before extracting fields. Swapping services preserved each hook's handling of that event.
* **Wire contract.** The MCP peers advertised identical tool definitions. The harness checked initialization, discovery, unknown-tool errors and the contents of alternating permit/deny replies. The SWI service implements the MCP methods needed by the demo. Its server identity and JSON whitespace differ from the Rust service. These results establish compatibility on the exercised paths only.
* **Timing.** See results.json for the measured medians and p95s. Fresh-hook timings include starting the hook, starting and consulting its private service, and waiting for exit. The client alternates implementation order over 30 measured exact-command events per implementation after five warm-ups each. Persistent-service timings measure 200 sequential Python-client JSON-RPC round trips per implementation, alternating allow and deny, after ten warm-ups. Each service runs its own batch. The latter measures a possible deployment shape, while the shipped host integration uses fresh processes. This was one machine and one run with the archived Rust debug-path binaries and interpreted Prolog. The SWI installation here used a small launcher to point at the unpacked Debian runtime. Absolute times include local scheduling and client overhead.

## Reproduce

With Python 3.9+, SWI-Prolog and the original archive extracted alongside this project:

```sh
python3 tests/compare.py ../latchguard
python3 tests/timeout_cleanup.py
python3 ../latchguard/tests/timeout_cleanup.py
# Requires Claude Code 2.1.332 on PATH. Each suite uses an isolated temporary configuration.
python3 tests/host_acceptance.py
python3 ../latchguard/tests/host_acceptance.py
```

The host and timeout suites are from the supplied archive. The SWI copies change fixture paths and copy the Prolog modules into disposable plugin installations. The separate Claude plugin-validation command was not verified. No Rust rebuild was performed.
