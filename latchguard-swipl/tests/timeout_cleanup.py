"""Regression: a timed-out private MCP service must not outlive its hook.

Linux-only; requires SWI-Prolog on PATH.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


def still_running(pid):
    stat = Path(f"/proc/{pid}/stat")
    if not stat.exists():
        return False
    # A zombie has terminated and holds no CPU, files, or other live resources.
    return stat.read_text().split(") ", 1)[1][0] != "Z"


def test_timeout_cleanup():
    assert sys.platform.startswith("linux"), "Linux process check only"
    with tempfile.TemporaryDirectory() as directory:
        temp = Path(directory)
        shutil.copytree(ROOT / "prolog", temp / "prolog")
        temp = temp / "bin"
        temp.mkdir()
        hook = temp / "latchguard-hook"
        service = temp / "latchguard-mcp"
        pidfile = temp / "service.pid"
        shutil.copy2(ROOT / "bin/latchguard-hook", hook)
        fault_source = (ROOT / "tests/fault_service.py").read_text()
        service.write_text(
            f"#!{sys.executable}\n"
            f"import os\nfrom pathlib import Path\n"
            f"Path({str(pidfile)!r}).write_text(str(os.getpid()))\n"
            + fault_source.replace("mode = sys.argv[1]", "mode = 'timeout'")
        )
        service.chmod(0o755)
        event = {
            "hook_event_name": "PreToolUse",
            "tool_name": "Bash",
            "tool_input": {"command": "printf LATCHGUARD_OK"},
        }
        proc = subprocess.Popen(
            [str(hook)], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, text=True,
        )
        pid = None
        try:
            proc.communicate(json.dumps(event), timeout=12)
            assert proc.returncode == 2, f"hook exit code {proc.returncode}"
            assert pidfile.exists(), "test service was not started"
            pid = int(pidfile.read_text())
            time.sleep(0.2)
            assert not still_running(pid), f"orphan service process {pid} after timeout"
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            if pid is None and pidfile.exists():
                pid = int(pidfile.read_text())
            if pid is not None and still_running(pid):
                os.kill(pid, 9)


if __name__ == "__main__":
    test_timeout_cleanup()
    print("PASS timeout cleanup")
