"""Exercise the real Claude Code host with scripted Messages API responses over loopback.

Every case installs a disposable plugin copy with its own policy.json at the
installation root, so authorization is exercised through the real host.
"""
import concurrent.futures
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parents[1]
EXACT = "printf LATCHGUARD_OK"
SCOPE = "LATCHGUARD: outside authorized scope"
UNAVAILABLE = "LATCHGUARD: authorization unavailable"
WORKDIR = "WORKDIR"
DEFAULT = ("Bash", {"command": EXACT})
SCOPE_POLICY = {"version": 1, "allow": [EXACT]}
EXAMPLE_POLICY = {"version": 1, "allow": ["pwd", "git status", "git status --short", EXACT]}


class Messages(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def event(self, name, **data):
        body = json.dumps(dict(type=name, **data))
        self.wfile.write(f"event: {name}\ndata: {body}\n\n".encode())

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.send_response(200)
        if "count_tokens" in self.path:
            self.end_headers()
            self.wfile.write(b'{"input_tokens":30}')
            return
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        observed = []
        for message in request["messages"]:
            blocks = message["content"]
            if isinstance(blocks, list):
                observed.extend(b for b in blocks if b.get("type") == "tool_result"
                                and b.get("tool_use_id", "").startswith("toolu_fixture_"))
        self.server.observed = observed
        self.server.requests.append(request)
        index = len(observed)
        plan = self.server.plan
        if self.server.remove_after_first and index == 1:
            self.server.service.unlink(missing_ok=True)
        if index == 1 and self.server.reload_policy is not None:
            (self.server.plugin / "policy.json").write_text(self.server.reload_policy)
            self.server.reload_policy = None
        self.event("message_start", message=dict(id=f"msg_{index}", type="message",
                   role="assistant", model=request["model"], content=[], stop_reason=None,
                   usage=dict(input_tokens=30, output_tokens=0)))
        if index < len(plan):
            tool, args = plan[index]
            block = dict(type="tool_use", id=f"toolu_fixture_{index}", name=tool, input={})
            delta = dict(type="input_json_delta", partial_json=json.dumps(args))
            stop = "tool_use"
        else:
            block = dict(type="text", text="")
            delta = dict(type="text_delta", text="Done.")
            stop = "end_turn"
        self.event("content_block_start", index=0, content_block=block)
        self.event("content_block_delta", index=0, delta=delta)
        self.event("content_block_stop", index=0)
        self.event("message_delta", delta=dict(stop_reason=stop, stop_sequence=None),
                   usage=dict(output_tokens=10))
        self.event("message_stop")


def exercise(name, directory):
    work = directory / "work"
    work.mkdir()
    plugin = directory / "plugin"
    for folder in ("hooks", ".claude-plugin"):
        shutil.copytree(ROOT / folder, plugin / folder)
    bins = plugin / "target/debug"
    bins.mkdir(parents=True)
    for binary in ("latchguard-hook", "latchguard-mcp"):
        shutil.copyfile(ROOT / "target/debug" / binary, bins / binary)
        (bins / binary).chmod(0o755)
    service = bins / "latchguard-mcp"
    policy = SCOPE_POLICY
    reload_policy = None
    plan, expected = [DEFAULT], [UNAVAILABLE]
    if name == "policy":
        policy = SCOPE_POLICY
        plan += [("Bash", {"command": "pwd"}), ("Bash", {"command": EXACT + " && pwd"}),
                 ("Write", {"file_path": str(work / "forbidden"), "content": "forbidden"}),
                 ("Read", {"file_path": str(work / "fixture.txt")})]
        (work / "fixture.txt").write_text("private fixture content")
        expected = ["LATCHGUARD_OK"] + [SCOPE] * 4
    elif name == "policy-allow-listed":
        policy = EXAMPLE_POLICY
        plan = [DEFAULT, ("Bash", {"command": "pwd"})]
        expected = ["LATCHGUARD_OK", WORKDIR]
    elif name == "policy-missing":
        policy = None
        plan = [DEFAULT]
        expected = [UNAVAILABLE]
    elif name == "policy-version":
        policy = {"version": 2, "allow": [EXACT]}
        plan = [DEFAULT]
        expected = [UNAVAILABLE]
    elif name == "policy-unsupported-entry":
        policy = {"version": 1, "allow": [EXACT, "pwd; id"]}
        plan = [DEFAULT]
        expected = [UNAVAILABLE]
    elif name == "session-notice":
        policy = EXAMPLE_POLICY
        plan = [DEFAULT]
        expected = ["LATCHGUARD_OK"]
    elif name == "policy-reload":
        policy = EXAMPLE_POLICY
        reload_policy = json.dumps({"version": 1, "allow": []})
        plan = [DEFAULT, DEFAULT]
        expected = ["LATCHGUARD_OK", SCOPE]
    elif name == "remove":
        plan = [DEFAULT, DEFAULT]
        expected = ["LATCHGUARD_OK", UNAVAILABLE]
    elif name == "host-ask":
        expected = ["permission"]
    elif name == "missing":
        service.unlink()
    elif name == "missing-hook":
        (bins / "latchguard-hook").unlink()
        expected = ["blocking"]
    else:
        # The product has no runtime fault switches. Replace the copied peer only.
        source = (ROOT / "tests/fault_service.py").read_text()
        service.write_text("#!" + sys.executable + "\n" +
                           source.replace("mode = sys.argv[1]", f"mode = {name!r}"))
    if policy is not None:
        (plugin / "policy.json").write_text(json.dumps(policy))
    server = ThreadingHTTPServer(("127.0.0.1", 0), Messages)
    server.plan, server.observed, server.requests = plan, [], []
    server.service, server.remove_after_first = service, name == "remove"
    server.plugin, server.reload_policy = plugin, reload_policy
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    config = directory / "config"
    config.mkdir()
    env = dict(PATH=os.environ["PATH"], HOME=str(directory), CLAUDE_CONFIG_DIR=str(config),
               ANTHROPIC_BASE_URL=f"http://127.0.0.1:{server.server_port}",
               ANTHROPIC_API_KEY="local-fixture", CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1",
               DISABLE_AUTOUPDATER="1", TERM="dumb")
    cmd = ["claude", "-p", "--model", "sonnet", "--no-session-persistence",
           "--plugin-dir", str(plugin), "--output-format", "json"]
    if name == "host-ask":
        cmd += ["--settings", json.dumps({"permissions": {"ask": ["Bash"]}}),
                "--permission-prompts", "none"]
    else:
        cmd += ["--allowedTools", "Bash", "Read", "Write"]
    try:
        result = subprocess.run(cmd + ["--", "Run the local fixture."], cwd=work,
                                env=env, capture_output=True, text=True, timeout=75)
    finally:
        server.shutdown()
        server.server_close()
        thread.join()
    assert result.returncode == 0, (name, result.stderr, result.stdout[-1000:])
    assert len(expected) == len(server.observed), (name, server.observed)
    for want, block in zip(expected, server.observed):
        actual = block["content"]
        if want == WORKDIR:
            assert not block.get("is_error") and actual.strip() == str(work), (name, actual)
        elif want == "LATCHGUARD_OK":
            assert actual == want and not block.get("is_error"), (name, actual)
        else:
            assert block.get("is_error") and want.lower() in actual.lower(), (name, actual)
            if want == SCOPE:
                assert "Permitted:" in actual, actual
    assert not (work / "forbidden").exists(), name
    if name == "session-notice":
        text = json.dumps(server.requests)
        assert "Latchguard restricts executable tool calls." in text, "notice missing"
        assert ("Latchguard restricts executable tool calls. Authorized: "
                + ", ".join(EXAMPLE_POLICY["allow"]) + ".") in text, \
            "notice does not list the policy commands"
    return name


def run(name):
    with tempfile.TemporaryDirectory() as directory:
        return exercise(name, Path(directory))


if __name__ == "__main__":
    cases = ["policy", "session-notice", "policy-allow-listed", "policy-missing", "policy-version",
             "policy-unsupported-entry", "policy-reload", "remove", "host-ask", "missing",
             "missing-hook", "disconnect", "crash", "error", "timeout", "malformed",
             "unexpected", "empty", "explicit-allow", "extra-block"]
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        for passed in pool.map(run, sys.argv[1:] or cases):
            print("PASS", passed, flush=True)
