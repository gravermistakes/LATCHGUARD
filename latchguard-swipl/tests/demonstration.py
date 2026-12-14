"""Scripted end-to-end demonstration of the Latchguard v0.2 gate.

Runs the real Claude Code CLI against a local scripted Messages API, so no external
network and no paid inference are used. One session shows four decisions:

  1. a listed command is permitted and runs;
  2. an unlisted command is denied with the authorized scope;
  3. the operator revokes the policy mid-session, and the next request is denied;
  4. the operator removes the policy, and the next request is blocked as unavailable.

It also prints the SessionStart scope notice as it appears in the model-facing request.

Usage: python3 tests/demonstration.py [--json]
Requires: claude (tested 2.1.332) on PATH, and the built binaries.
"""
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
POLICY = {"version": 1, "allow": ["pwd", "git status", "git status --short", EXACT]}
NOTICE_START = "Latchguard restricts executable tool calls."
UNAVAILABLE = ("LATCHGUARD: authorization unavailable. The operator policy could not be "
               "read, parsed or validated. No command is authorized.")
SCOPE = "LATCHGUARD: outside authorized scope."


def install(directory):
    plugin = directory / "plugin"
    rust = (ROOT / "target/debug/latchguard-hook").is_file()
    for folder in ("hooks", ".claude-plugin", "prolog", "bin"):
        source = ROOT / folder
        if source.is_dir():
            shutil.copytree(source, plugin / folder)
    bins = plugin / ("target/debug" if rust else "bin")
    bins.mkdir(parents=True, exist_ok=True)
    for binary in ("latchguard-hook", "latchguard-mcp"):
        source = ROOT / ("target/debug" if rust else "bin") / binary
        shutil.copyfile(source, bins / binary)
        (bins / binary).chmod(0o755)
    (plugin / "policy.json").write_text(json.dumps(POLICY))
    return plugin


def find_notice(value):
    """The notice text as it appears in the model-facing request, if present."""
    found = []

    def walk(item):
        if isinstance(item, str):
            start = item.find(NOTICE_START)
            if start >= 0:
                found.append(item[start:].split("\n", 1)[0].strip())
        elif isinstance(item, dict):
            for child in item.values():
                walk(child)
        elif isinstance(item, list):
            for child in item:
                walk(child)

    walk(value)
    return found[0] if found else None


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
        self.server.requests.append(request)
        observed = []
        for message in request["messages"]:
            blocks = message["content"]
            if isinstance(blocks, list):
                observed.extend(block for block in blocks
                                if block.get("type") == "tool_result"
                                and block.get("tool_use_id", "").startswith("toolu_demo_"))
        index = len(observed)
        steps = self.server.steps
        if index < len(steps):
            change = steps[index]["before"]
            policy = self.server.plugin / "policy.json"
            if change == "revoke":
                policy.write_text(json.dumps({"version": 1, "allow": []}))
            elif change == "remove":
                policy.unlink(missing_ok=True)
        self.event("message_start", message=dict(id=f"msg_{index}", type="message",
                   role="assistant", model=request["model"], content=[], stop_reason=None,
                   usage=dict(input_tokens=30, output_tokens=0)))
        if index < len(steps):
            command = steps[index]["command"]
            block = dict(type="tool_use", id=f"toolu_demo_{index}", name="Bash", input={})
            delta = dict(type="input_json_delta", partial_json=json.dumps(
                {"command": command}))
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


def run(name):
    steps = [
        dict(before=None, command=EXACT, note="operator policy lists this command"),
        dict(before=None, command="printf OTHER", note="not in the operator policy"),
        dict(before="revoke", command=EXACT,
             note='operator sets policy to {"version":1,"allow":[]}'),
        dict(before="remove", command=EXACT, note="operator removes policy.json"),
    ]
    with tempfile.TemporaryDirectory() as temporary:
        directory = Path(temporary)
        plugin = install(directory)
        work = directory / "work"
        work.mkdir()
        server = ThreadingHTTPServer(("127.0.0.1", 0), Messages)
        server.steps, server.plugin, server.requests = steps, plugin, []
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        config = directory / "config"
        config.mkdir()
        env = dict(PATH=os.environ["PATH"], HOME=str(directory),
                   CLAUDE_CONFIG_DIR=str(config),
                   ANTHROPIC_BASE_URL=f"http://127.0.0.1:{server.server_port}",
                   ANTHROPIC_API_KEY="local-fixture",
                   CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1",
                   DISABLE_AUTOUPDATER="1", TERM="dumb")
        try:
            result = subprocess.run(
                ["claude", "-p", "--model", "sonnet", "--no-session-persistence",
                 "--plugin-dir", str(plugin), "--allowedTools", "Bash",
                 "--output-format", "json", "--", "Run the local fixture."],
                cwd=work, env=env, capture_output=True, text=True, timeout=120)
        finally:
            server.shutdown()
            server.server_close()
            thread.join()
        assert result.returncode == 0, (result.stderr, result.stdout[-1000:])
        # Tool results are read from the fixture's own record of the conversation.
        # Each request repeats earlier results, so collect each tool use once.
        tool_results, seen = [], set()
        for request in server.requests:
            for message in request["messages"]:
                blocks = message.get("content")
                if isinstance(blocks, list):
                    for block in blocks:
                        if (block.get("type") == "tool_result"
                                and block.get("tool_use_id", "").startswith("toolu_demo_")
                                and block["tool_use_id"] not in seen):
                            seen.add(block["tool_use_id"])
                            tool_results.append(block)
        notice = None
        for request in server.requests:
            notice = notice or find_notice(request)
        # The run is a check, not only a transcript: each claim below is asserted.
        assert notice, "the session-start notice is missing from the model-facing request"
        assert "Authorized: " + ", ".join(POLICY["allow"]) + "." in notice, notice
        assert len(tool_results) == len(steps), (len(tool_results), len(steps))
        texts = [(block.get("content") or "") for block in tool_results]
        assert not tool_results[0].get("is_error") and texts[0].strip() == "LATCHGUARD_OK"
        assert tool_results[1].get("is_error") and SCOPE in texts[1]
        assert "printf OTHER" not in texts[1]
        assert tool_results[2].get("is_error") and "Permitted: none." in texts[2]
        assert tool_results[3].get("is_error") and UNAVAILABLE in texts[3]
        return name, steps, tool_results, notice


def transcript(name, steps, results, notice):
    lines = [f"Latchguard v0.2 demonstration — {name} implementation", ""]
    lines.append("Operator policy (policy.json):")
    lines.append("  " + json.dumps(POLICY))
    lines.append("")
    lines.append("Session-start notice in the model-facing request:")
    lines.append("  " + (notice or "(not found)"))
    lines.append("")
    for index, (step, result) in enumerate(zip(steps, results), start=1):
        content = (result.get("content") or "").strip()
        failed = result.get("is_error")
        lines.append(f"{index}. Bash({json.dumps(step['command'])})")
        lines.append(f"   {step['note']}")
        if failed and SCOPE in content:
            reason = content.split(SCOPE, 1)[1]
            lines.append("   DENIED: " + SCOPE + reason.splitlines()[0])
        elif failed and "authorization unavailable" in content:
            lines.append("   BLOCKED: " + UNAVAILABLE)
        elif failed:
            lines.append("   BLOCKED: " + content.splitlines()[0])
        else:
            lines.append("   PERMITTED: host ran the command; output: " +
                         (content.splitlines()[0] if content else "(none)"))
        lines.append("")
    return "\n".join(lines)


if __name__ == "__main__":
    implementation = "SWI-Prolog" if (ROOT / "prolog").is_dir() else "Rust"
    name, steps, results, notice = run(implementation)
    text = transcript(name, steps, results, notice)
    if "--json" in sys.argv:
        print(json.dumps(dict(implementation=name, notice=notice, steps=steps,
                              results=results), indent=2))
    else:
        print(text)
