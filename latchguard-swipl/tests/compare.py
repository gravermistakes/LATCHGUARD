"""Pass the unpacked reference plugin root as argv[1]. Prints JSON on success.

Both implementations read <installation root>/policy.json, so every disposable
installation below gets its own copy of the same policy.
"""
import json
import math
from pathlib import Path
import platform
import shutil
from statistics import median
import subprocess
import sys
import tempfile
from time import perf_counter_ns

ROOT = Path(__file__).resolve().parents[1]
EXACT = "printf LATCHGUARD_OK"
POLICY = {"version": 1, "allow": ["pwd", "git status", "git status --short", EXACT]}
POLICY_TEXT = json.dumps(POLICY)
SCOPE_PREFIX = "LATCHGUARD: outside authorized scope."
EVENT_LIMIT = 1024 * 1024
POLICY_LIMIT = 65536
REASON = SCOPE_PREFIX + " Permitted: " + ", ".join(POLICY["allow"]) + "."
SCOPE = REASON + "\n"
DOWN = ("LATCHGUARD: authorization unavailable. The operator policy could not be read, "
        "parsed or validated. No command is authorized.\n")
PERMIT = (0, "{}\n", "")
NOTICE = ("Latchguard restricts executable tool calls. Authorized: "
          + ", ".join(POLICY["allow"]) + ". Ask the operator for expanded scope.\n")
DENY = (2, "", SCOPE)
BLOCK = (2, "", DOWN)
DENIAL = {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                 "permissionDecisionReason": REASON}}


def event(tool="Bash", command=EXACT):
    return dict(tool_name=tool, tool_input=dict(command=command), hook_event_name="PreToolUse")


def encode(value):
    return json.dumps(value).encode()


def hook_cases():
    for i, command in enumerate(["pwd", "git status", "git status --short", EXACT]):
        yield f"allowed-{i}", encode(event(command=command)), PERMIT
    for i, command in enumerate(["", EXACT + " ", EXACT.lower(), EXACT + " && pwd",
                                 "printf\tLATCHGUARD_OK", EXACT + "\n", EXACT + "\0",
                                 "printf LATCHGUARD_ＯＫ", "pwd; id", "pwd | id", "pwd > out",
                                 "printf $(id)", "printf `id`", "printf %s", "sh -c pwd",
                                 "X=1 pwd", "git status --porcelain", "printf OTHER",
                                 None, True, 7, [], {}]):
        yield f"command-{i}", encode(event(command=command)), DENY
    for tool in ["Read", "Write", "bash", ""]:
        yield f"tool-{tool!r}", encode(event(tool)), DENY
    for tool in [None, 1]:
        yield f"tool-{tool!r}", encode(event(tool)), BLOCK
    for k in event():
        e = event()
        del e[k]
        yield "missing-" + k, encode(e), BLOCK
    for v in [None, 1, [], {}]:
        yield f"input-{v!r}", encode(dict(event(), tool_input=v)), DENY if v == {} else BLOCK
    yield "wrong-event", encode(dict(event(), hook_event_name="PostToolUse")), BLOCK
    yield "extra-fields", encode(dict(event(), ignored=["abc", 1.1, True, None])), PERMIT
    yield "escaped-string", encode(event()).replace(b"Bash", br"B\u0061sh"), PERMIT
    base = encode(event())
    yield "event-at-limit", base + b" " * (EVENT_LIMIT - len(base)), PERMIT
    yield "event-over-limit", base + b" " * (EVENT_LIMIT + 1 - len(base)), BLOCK
    duplicate = '{"version":1,"allow":["pwd"],"allow":["pwd"]}'
    for i, raw in enumerate([b"", b"[]", b"{", duplicate.encode(), encode(event()) + b" null",
                             encode(event())[:-1] + b',}', encode(event())[:-1] + b',"extra":"\xff"}']):
        yield f"invalid-{i}", raw, BLOCK


def invoke(hook, raw):
    p = subprocess.run([hook], input=raw, capture_output=True, timeout=12)
    return p.returncode, p.stdout.decode(), p.stderr.decode()


def summary(samples):
    return dict(n=len(samples), median_ms=round(median(samples), 4),
                p95_ms=round(sorted(samples)[math.ceil(.95 * len(samples)) - 1], 4))


def server_test(binary):
    proc = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def send(method, params, number=None):
        q = dict(jsonrpc="2.0", method=method, params=params)
        if number is not None:
            q["id"] = number
        print(json.dumps(q), file=proc.stdin, flush=True)
        if number is not None:
            r = json.loads(proc.stdout.readline())
            assert r["id"] == number and r["jsonrpc"] == "2.0"
            return r

    try:
        init = send("initialize", dict(protocolVersion="2025-11-25", capabilities={},
                                       clientInfo=dict(name="comparison", version="1")), 0)
        assert init["result"]["protocolVersion"] == "2025-11-25"
        send("notifications/initialized", {})
        tools = send("tools/list", {}, 1)["result"]["tools"]
        assert [t["name"] for t in tools] == ["authorize"]
        assert send("tools/call", dict(name="unknown"), 2)["error"]["code"] == -32602
        latencies = []
        for i in range(210):
            args = dict(tool_name="Bash", command=EXACT if i % 2 == 0 else "printf OTHER")
            start = perf_counter_ns()
            result = send("tools/call", dict(name="authorize", arguments=args), i + 3)["result"]
            elapsed = (perf_counter_ns() - start) / 1e6
            if i >= 10:
                latencies.append(elapsed)
            block, = result["content"]
            assert block["type"] == "text" and result.get("isError", False) is False
            expected = {} if i % 2 == 0 else DENIAL
            assert json.loads(block["text"]) == expected
        return tools, summary(latencies)
    finally:
        proc.stdin.close()
        proc.wait(timeout=3)


def install(base, hook_impl, service_impl, sources):
    """Disposable installation with one shared policy at the installation root."""
    location = base / (hook_impl + "-" + service_impl)
    (location / "target/debug").mkdir(parents=True)
    (location / "bin").mkdir()
    shutil.copytree(ROOT / "prolog", location / "prolog")
    (location / "policy.json").write_text(POLICY_TEXT)

    def place(impl, folder, destination):
        name = f"latchguard-{folder}"
        shutil.copy2(sources[impl] / name, destination / name)
        if impl == "swipl":
            (destination / name).chmod(0o755)

    # The Rust hook looks for its peer next to itself; the SWI hook uses bin/.
    # Every service copy resolves the policy from the installation root.
    place(hook_impl, "hook", location / "target/debug" if hook_impl == "rust" else location / "bin")
    place(service_impl, "mcp", location / "target/debug")
    place(service_impl, "mcp", location / "bin")
    return location


def main():
    rust = Path(sys.argv[1]).resolve() / "target/debug"
    sources = dict(rust=rust, swipl=ROOT / "bin")
    report = dict(platform=platform.platform(),
                  swipl=subprocess.check_output(["swipl", "--version"], text=True).strip(),
                  policy=POLICY, hook_cases={}, fresh_hook={}, persistent_rpc={},
                  policy_faults={})
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp)
        locations = {}
        for h in sources:
            for s in sources:
                location = install(base, h, s, sources)
                locations[(h, s)] = location
                hook = (location / "target/debug/latchguard-hook") if h == "rust" \
                    else (location / "bin/latchguard-hook")
                passed = []
                for label, raw, want in hook_cases():
                    got = invoke(hook, raw)
                    assert got == want, (h, s, label, got, want)
                    passed.append(label)
                report["hook_cases"][location.name] = len(passed)

        # Identical fail-closed behavior for every invalid policy in every pairing.
        faults = {
            "malformed": "{",
            "duplicate-key": '{"version":1,"allow":["pwd"],"allow":["pwd"]}',
            "oversize": POLICY_TEXT + " " * (POLICY_LIMIT + 1 - len(POLICY_TEXT)),
            "array-policy": '[1,["pwd"]]',
            "directory": None,
        }
        for (h, s), location in locations.items():
            hook = (location / "target/debug/latchguard-hook") if h == "rust" \
                else (location / "bin/latchguard-hook")
            path = location / "policy.json"
            for name, text in faults.items():
                if path.exists():
                    path.unlink()
                if text is None:
                    path.mkdir()
                else:
                    path.write_text(text)
                assert invoke(hook, encode(event())) == BLOCK, (h, s, name)
                if text is None:
                    path.rmdir()
            path.write_text(POLICY_TEXT)
            report["policy_faults"][location.name] = sorted(faults)

        # Fresh-hook timing uses each implementation's own installation.
        raw = encode(event())
        timings = {key: [] for key in sources}
        for i in range(35):
            for name in list(sources)[::1 if i % 2 == 0 else -1]:
                location = locations[(name, name)]
                hook = (location / "target/debug/latchguard-hook") if name == "rust" \
                    else (location / "bin/latchguard-hook")
                start = perf_counter_ns()
                assert invoke(hook, raw) == PERMIT, (name, "fresh hook timing")
                if i >= 5:
                    timings[name].append((perf_counter_ns() - start) / 1e6)
        report["fresh_hook"] = {k: summary(v) for k, v in timings.items()}

    notices = []
    schemas = []
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp)
        for name in sources:
            location = install(base, name, name, sources)
            binary = location / ("target/debug/latchguard-mcp" if name == "rust"
                                 else "bin/latchguard-mcp")
            tools, report["persistent_rpc"][name] = server_test(binary)
            schemas.append(tools)
            scope = subprocess.run([str(binary), "--scope"], capture_output=True,
                                   text=True, timeout=10)
            assert scope.returncode == 0 and scope.stderr == "", (name, scope)
            notices.append(scope.stdout)
    assert schemas[0] == schemas[1]
    assert notices[0] == notices[1] == NOTICE, notices
    report["scope_notice"] = notices[0].strip()
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
