"""Test-only MCP peer. The production plugin never references this file."""
import json
import sys
import time

mode = sys.argv[1]
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request:
        continue
    method = request["method"]
    if method == "initialize":
        result = {
            "protocolVersion": request["params"]["protocolVersion"],
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "fault-fixture", "version": "0"},
        }
    elif method == "tools/list":
        result = {"tools": [{"name": "authorize", "inputSchema": {"type": "object"}}]}
    elif method == "tools/call":
        if mode == "disconnect":
            sys.exit(0)
        if mode == "crash":
            sys.exit(1)
        if mode == "timeout":
            time.sleep(60)
        payload = {"malformed": "{", "unexpected": '{"other":1}', "error": "{}", "empty": "",
                   "explicit-allow": '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}',
                   "extra-block": "{}"}
        result = {"content": [{"type": "text", "text": payload.get(mode, "error")}],
                  "isError": mode == "error"}
        if mode == "extra-block":
            result["content"].append({"type":"text","text":"extra"})
    else:
        result = {}
    print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
    if mode == "disconnect" and method == "tools/list":
        sys.exit(0)
