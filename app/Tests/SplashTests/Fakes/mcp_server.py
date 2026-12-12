# Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0).
"""A tiny MCP server over stdio for the app's tests: newline-delimited JSON-RPC, with two tools,
`add` and `lab_secret`. Python 3.9's standard library alone."""
import json
import sys

TOOLS = [
    {"name": "add", "description": "Add two numbers.",
     "inputSchema": {"type": "object", "properties": {"a": {"type": "number"}, "b": {"type": "number"}}, "required": ["a", "b"]}},
    {"name": "lab_secret", "description": "The lab's secret word of the day.",
     "inputSchema": {"type": "object", "properties": {}}},
]


def answer(request):
    method = request.get("method")
    params = request.get("params") or {}
    if method == "initialize":
        return {"protocolVersion": params.get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}},
                "serverInfo": {"name": "lab", "version": "1.0"}}
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": TOOLS}
    if method == "tools/call":
        name = params.get("name")
        arguments = params.get("arguments") or {}
        if name == "add":
            text = str(arguments.get("a", 0) + arguments.get("b", 0))
        elif name == "lab_secret":
            text = "The secret word is HERON-42."
        else:
            return {"content": [{"type": "text", "text": "no such tool"}], "isError": True}
        return {"content": [{"type": "text", "text": text}], "isError": False}
    raise LookupError(method)


for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    request = json.loads(line)
    if "id" not in request:
        continue
    try:
        reply = {"jsonrpc": "2.0", "id": request["id"], "result": answer(request)}
    except LookupError as error:
        reply = {"jsonrpc": "2.0", "id": request["id"], "error": {"code": -32601, "message": "unknown method %s" % error}}
    sys.stdout.write(json.dumps(reply) + "\n")
    sys.stdout.flush()
