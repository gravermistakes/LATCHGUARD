"""Pass the unpacked reference plugin root as argv[1]. Prints JSON on success."""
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
SCOPE = f"LATCHGUARD: outside authorized scope. Permitted: Bash with exact command '{EXACT}'.\n"
DOWN = f"LATCHGUARD: authorization unavailable or invalid. Permitted scope: Bash with exact command '{EXACT}'.\n"
PERMIT = (0, "{}\n", "")
DENY = (2, "", SCOPE)
BLOCK = (2, "", DOWN)


def event(tool="Bash", command=EXACT):
    return dict(tool_name=tool, tool_input=dict(command=command), hook_event_name="PreToolUse")


def encode(value):
    return json.dumps(value).encode()


def hook_cases():
    for i, command in enumerate([EXACT, "", EXACT + " ", EXACT.lower(), EXACT + " && pwd",
                                 "printf\tLATCHGUARD_OK", EXACT + "\n", EXACT + "\0",
                                 "printf LATCHGUARD_ＯＫ", None, True, 7, [], {}]):
        yield f"command-{i}", encode(event(command=command)), PERMIT if i == 0 else DENY
    for tool in ["Read", "Write", "bash", "", None, 1]:
        yield f"tool-{tool!r}", encode(event(tool)), DENY if isinstance(tool,str) else BLOCK
    for k in event():
        e = event()
        del e[k]
        yield "missing-" + k, encode(e), BLOCK
    for v in [None, 1, [], {}]:
        yield f"input-{v!r}", encode(dict(event(),tool_input=v)), DENY if v == {} else BLOCK
    yield "wrong-event", encode(dict(event(),hook_event_name="PostToolUse")), BLOCK
    yield "extra-fields", encode(dict(event(),ignored=["abc",1.1,True,None])), PERMIT
    yield "escaped-string", encode(event()).replace(b"Bash",br"B\u0061sh"), PERMIT
    for i, raw in enumerate([b"", b"[]", b"{", encode(event())+b" null",
                             encode(event())[:-1]+b',}', encode(event())[:-1]+b',"extra":"\xff"}']):
        yield f"invalid-{i}", raw, BLOCK


def invoke(hook, raw):
    p = subprocess.run([hook],input=raw,capture_output=True,timeout=12)
    return p.returncode, p.stdout.decode(), p.stderr.decode()


def summary(samples):
    return dict(n=len(samples),median_ms=round(median(samples),4),
                p95_ms=round(sorted(samples)[math.ceil(.95*len(samples))-1],4))


def server_test(binary):
    proc = subprocess.Popen([binary],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
    def send(method, params, number=None):
        q = dict(jsonrpc="2.0",method=method,params=params)
        if number is not None:
            q["id"] = number
        print(json.dumps(q),file=proc.stdin,flush=True)
        if number is not None:
            r = json.loads(proc.stdout.readline())
            assert r["id"] == number and r["jsonrpc"] == "2.0"
            return r

    try:
        init = send("initialize",dict(protocolVersion="2025-11-25",capabilities={},
                                      clientInfo=dict(name="comparison",version="1")),0)
        assert init["result"]["protocolVersion"] == "2025-11-25"
        send("notifications/initialized",{})
        tools = send("tools/list",{},1)["result"]["tools"]
        assert [t["name"] for t in tools] == ["authorize"]
        assert send("tools/call",dict(name="unknown"),2)["error"]["code"] == -32602
        latencies = []
        for i in range(210):
            args = dict(tool_name="Bash",command=EXACT if i%2==0 else "pwd")
            start = perf_counter_ns()
            result = send("tools/call",dict(name="authorize",arguments=args),i+3)["result"]
            elapsed = (perf_counter_ns()-start)/1e6
            if i >= 10:
                latencies.append(elapsed)
            block, = result["content"]
            assert block["type"]=="text" and result.get("isError",False) is False
            expected = {} if i%2==0 else dict(hookSpecificOutput=dict(hookEventName="PreToolUse",
                        permissionDecision="deny",permissionDecisionReason=SCOPE.strip()))
            assert json.loads(block["text"]) == expected
        return tools, summary(latencies)
    finally:
        proc.stdin.close()
        proc.wait(timeout=3)


def main():
    rust = Path(sys.argv[1]).resolve() / "target/debug"
    sources = dict(rust=rust,swipl=ROOT/"bin")
    report = dict(platform=platform.platform(),
                  swipl=subprocess.check_output(["swipl","--version"],text=True).strip(),
                  hook_cases={},fresh_hook={},persistent_rpc={})
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp)
        for h in sources:
            for s in sources:
                location = base / (h+"-"+s)
                bins = location / "bin"
                bins.mkdir(parents=True)
                shutil.copytree(ROOT/"prolog",location/"prolog")
                hook = bins/"latchguard-hook"
                shutil.copy2(sources[h]/hook.name,hook)
                shutil.copy2(sources[s]/"latchguard-mcp",bins/"latchguard-mcp")
                passed = []
                for label,raw,want in hook_cases():
                    got = invoke(hook,raw)
                    # serde skips the unknown top-level field without validating its string.
                    if label == "invalid-5" and h == "rust":
                        want = PERMIT
                    assert got == want,(h,s,label,got,want)
                    passed.append(label)
                report["hook_cases"][location.name] = len(passed)
    schemas = []
    for name,bins in sources.items():
        tools,report["persistent_rpc"][name] = server_test(bins/"latchguard-mcp")
        schemas.append(tools)
    assert schemas[0] == schemas[1]
    raw = encode(event())
    timings = {key:[] for key in sources}
    for i in range(35):
        for name in list(sources)[::1 if i%2==0 else -1]:
            start = perf_counter_ns()
            assert invoke(sources[name]/"latchguard-hook",raw) == PERMIT
            if i>=5:
                timings[name].append((perf_counter_ns()-start)/1e6)
    report["fresh_hook"] = {k:summary(v) for k,v in timings.items()}
    print(json.dumps(report,indent=2))


if __name__=="__main__":
    main()
