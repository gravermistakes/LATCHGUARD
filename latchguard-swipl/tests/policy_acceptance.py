"""Policy acceptance tests for the SWI-Prolog implementation.

Each case builds a disposable plugin installation (prolog/, bin/ and policy.json at the
root) and runs bin/latchguard-hook. The hook must read the installation policy, never the
current working directory, and must deny when the policy is missing or invalid.
"""
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SCOPE_PREFIX = "LATCHGUARD: outside authorized scope."
UNAVAILABLE = ("LATCHGUARD: authorization unavailable. The operator policy could not be "
               "read, parsed or validated. No command is authorized.")
EXAMPLE = '{"version":1,"allow":["pwd","git status","git status --short","printf LATCHGUARD_OK"]}'
# Must match max_event_bytes/1 in hook.pl and MAX_EVENT_BYTES in the Rust hook.
EVENT_LIMIT = 1024 * 1024
# Must match max_policy_bytes/1 in policy.pl and MAX_POLICY_BYTES in the Rust service.
POLICY_LIMIT = 65536


class Plugin:
    def __init__(self, policy=EXAMPLE):
        self._dir = tempfile.TemporaryDirectory()
        self.root = Path(self._dir.name)
        for name in ("prolog", "bin", "hooks", ".claude-plugin"):
            source = ROOT / name
            if source.exists():
                shutil.copytree(source, self.root / name)
        for entry in (self.root / "bin").iterdir():
            entry.chmod(0o755)
        if policy is not None:
            self.write_policy(policy)

    def write_policy(self, text):
        (self.root / "policy.json").write_text(text)

    def notice(self):
        proc = subprocess.run([str(self.root / "bin/latchguard-mcp"), "--scope"],
                              capture_output=True, timeout=20)
        return proc.returncode, proc.stdout.decode(), proc.stderr.decode()

    def run(self, event, cwd=None):
        raw = event if isinstance(event, bytes) else json.dumps(event).encode()
        proc = subprocess.run([str(self.root / "bin/latchguard-hook")], input=raw,
                              cwd=str(cwd or self.root), capture_output=True, timeout=20)
        return proc.returncode, proc.stdout.decode(errors="replace"), proc.stderr.decode(errors="replace")

    def close(self):
        self._dir.cleanup()


def event(tool="Bash", command="printf LATCHGUARD_OK"):
    value = {"hook_event_name": "PreToolUse", "tool_name": tool, "tool_input": {}}
    if command is not None:
        value["tool_input"]["command"] = command
    return value


def check(name, condition, detail=""):
    if not condition:
        raise AssertionError(f"{name}: {detail}")
    print("PASS", name, flush=True)


def expect_scope(plugin, command, name):
    code, out, err = plugin.run(event("Bash", command))
    check(name, code == 2 and out == "" and err.startswith(SCOPE_PREFIX) and "Permitted:" in err,
          (code, out, err))


def expect_unavailable(plugin, name, command="pwd"):
    code, out, err = plugin.run(event("Bash", command))
    check(name, code == 2 and out == "" and err.strip() == UNAVAILABLE, (code, out, err))


def main():
    plugin = Plugin()
    try:
        code, out, err = plugin.run(event("Bash", "git status --short"))
        check("listed-command-permitted", (code, out, err) == (0, "{}\n", ""), (code, out, err))

        expect_scope(plugin, "printf OTHER", "unlisted-command-denied")
        for command in ["printf LATCHGUARD_OK && pwd", "pwd; id", "printf $(id)",
                        "printf LATCHGUARD_OK > out", "sh -c pwd"]:
            expect_scope(plugin, command, f"composed-denied-{command}")

        for tool, command in [("Read", None), ("Write", "pwd"), ("bash", "pwd")]:
            code, out, err = plugin.run(event(tool, command))
            check(f"tool-binding-{tool}", code == 2 and err.startswith(SCOPE_PREFIX), (code, out, err))

        for policy in ["", "{", "[]", '{"version":2,"allow":["pwd"]}',
                       '{"version":1,"allow":"pwd"}', '{"version":1,"allow":["pwd"],"extra":1}',
                       '{"version":1,"allow":["pwd","pwd"]}',
                       '{"version":1,"allow":["pwd; id"]}',
                       '{"version":1,"allow":["printf $(id)"]}',
                       '{"version":1,"allow":["pwd "]} ']:
            bad = Plugin(policy)
            try:
                expect_unavailable(bad, f"bad-policy-{policy[:24]!r}")
            finally:
                bad.close()

        missing = Plugin(None)
        try:
            expect_unavailable(missing, "missing-policy")
        finally:
            missing.close()

        unreadable = Plugin()
        try:
            path = unreadable.root / "policy.json"
            path.chmod(0o000)
            if os.access(path, os.R_OK):
                print("SKIP unreadable-policy (mode bits ignored)", flush=True)
            else:
                expect_unavailable(unreadable, "unreadable-policy")
            path.chmod(stat.S_IRUSR | stat.S_IWUSR)
        finally:
            unreadable.close()

        reread = Plugin('{"version":1,"allow":["pwd"]}')
        try:
            code, _, _ = reread.run(event("Bash", "pwd"))
            check("reread-first-permit", code == 0, code)
            reread.write_policy('{"version":1,"allow":[]}')
            expect_scope(reread, "pwd", "reread-second-deny")
        finally:
            reread.close()

        decoy = Plugin('{"version":1,"allow":["pwd"]}')
        elsewhere = tempfile.TemporaryDirectory()
        try:
            Path(elsewhere.name, "policy.json").write_text(
                '{"version":1,"allow":["printf LATCHGUARD_OK"]}')
            code, out, err = decoy.run(event("Bash", "printf LATCHGUARD_OK"), cwd=elsewhere.name)
            check("cwd-decoy-ignored", code == 2 and err.startswith(SCOPE_PREFIX), (code, out, err))
            code, out, _ = decoy.run(event("Bash", "pwd"), cwd=elsewhere.name)
            check("install-policy-used", (code, out) == (0, "{}\n"), (code, out))
        finally:
            elsewhere.cleanup()
            decoy.close()

        raw = (b'{"hook_event_name":"PreToolUse","tool_name":"Bash",'
               b'"tool_input":{"command":"printf LATCHGUARD_OK"},"note":"\xff"}')
        code, out, err = plugin.run(raw)
        check("invalid-utf8-metadata-unavailable",
              code == 2 and out == "" and err.strip() == UNAVAILABLE, (code, out, err))

        for name, text, want in [
            ("scope-valid", EXAMPLE,
             "Latchguard restricts executable tool calls. Authorized: pwd, git status, "
             "git status --short, printf LATCHGUARD_OK. Ask the operator for expanded "
             "scope.\n"),
            ("scope-empty", '{"version":1,"allow":[]}',
             "Latchguard restricts executable tool calls. Authorized: none. Ask the "
             "operator for expanded scope.\n"),
            ("scope-array", '[1,["pwd"]]', UNAVAILABLE + "\n"),
            ("scope-duplicate", '{"version":1,"allow":["pwd"],"allow":["pwd"]}',
             UNAVAILABLE + "\n"),
        ]:
            scoped = Plugin(text)
            try:
                code, out, err = scoped.notice()
                check(name, (code, out, err) == (0, want, ""), (code, out, err))
            finally:
                scoped.close()

        missing_scope = Plugin(None)
        try:
            code, out, err = missing_scope.notice()
            check("scope-missing", (code, out, err) == (0, UNAVAILABLE + "\n", ""),
                  (code, out, err))
        finally:
            missing_scope.close()

        base = json.dumps(event()).encode()
        code, out, err = plugin.run(base + b" " * (EVENT_LIMIT - len(base)))
        check("event-at-limit-permitted", (code, out, err) == (0, "{}\n", ""), (code, out, err))
        code, out, err = plugin.run(base + b" " * (EVENT_LIMIT + 1 - len(base)))
        check("event-over-limit-unavailable",
              code == 2 and out == "" and err.strip() == UNAVAILABLE, (code, out, err))

        for name, text in [
            ("duplicate-key", '{"version":1,"allow":["pwd"],"allow":["pwd"]}'),
            ("duplicate-version", '{"version":1,"version":1,"allow":["pwd"]}'),
            ("oversize-policy",
             '{"version":1,"allow":["pwd"]}' + " " * (POLICY_LIMIT + 1)),
        ]:
            bad = Plugin(text)
            try:
                expect_unavailable(bad, f"policy-{name}")
            finally:
                bad.close()

        typed = Plugin(None)
        try:
            path = typed.root / "policy.json"
            path.mkdir()
            expect_unavailable(typed, "policy-directory")
            path.rmdir()
            os.mkfifo(path)
            expect_unavailable(typed, "policy-fifo")
        finally:
            typed.close()
    finally:
        plugin.close()


if __name__ == "__main__":
    main()
