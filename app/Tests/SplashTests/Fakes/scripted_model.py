# Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0).
"""A scripted stand-in for the model, for the tests that run the real OpenCode (RealOpenCodeTests):
an OpenAI-compatible /v1/chat/completions that plays the steps of a script, one for each request of
a conversation, so that OpenCode makes exactly the tool calls a test names.
`scripted_model.py PORT SCRIPT.json LOG.jsonl`.

A step is {"text": ...}, {"tool": NAME, "args": {...}} or {"tools": [[NAME, {...}], ...]}, each
with an optional "reasoning", "say" (text before its tool calls), "delay" (seconds before it
answers) and "pace" (seconds between the pieces its text is cut into at "|"). The step played is
the count of the assistant's messages in the request; a request with no tools, as one for a title,
gets a short text. Each request is logged, with its last messages, as OpenCode sent them. Python
3.9's standard library alone."""
import json
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT, SCRIPT, LOG = int(sys.argv[1]), sys.argv[2], sys.argv[3]
LOCK = threading.Lock()


def log(entry):
    with LOCK, open(LOG, "a") as stream:
        stream.write(json.dumps(entry) + "\n")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):
        body = {"data": [{"id": "M", "object": "model"}]} if self.path.startswith("/v1/models") else {}
        data = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        request = json.loads(self.rfile.read(length) or b"{}")
        messages = request.get("messages", [])
        steps = json.load(open(SCRIPT))
        played = sum(1 for message in messages if message.get("role") == "assistant")
        tools = [tool.get("function", {}).get("name") for tool in request.get("tools") or []]
        log({"at": time.time(), "played": played, "tools": tools, "roles": [m.get("role") for m in messages],
             "last": messages[-3:], "effort": request.get("reasoning_effort"),
             "system": (messages[0].get("content") if messages and messages[0].get("role") == "system" else None)
             if played == 0 else None})
        if not tools:
            step = {"text": "A title"}
        elif played < len(steps):
            step = steps[played]
        else:
            step = {"text": "Done."}
        time.sleep(step.get("delay", 0))
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()

        def chunk(delta, finish=None):
            body = {"id": "chatcmpl-1", "object": "chat.completion.chunk", "created": int(time.time()), "model": "M",
                    "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
            self.wfile.write(("data: " + json.dumps(body) + "\n\n").encode())
            self.wfile.flush()

        try:
            chunk({"role": "assistant", "content": ""})
            if step.get("reasoning"):
                chunk({"reasoning_content": step["reasoning"]})
            calls = step.get("tools") or ([[step["tool"], step.get("args", {})]] if step.get("tool") else [])
            said = step.get("say") if calls else step.get("text", "")
            for piece in (said or "").split("|"):
                if piece:
                    chunk({"content": piece})
                    time.sleep(step.get("pace", 0))
            for index, (name, arguments) in enumerate(calls):
                chunk({"tool_calls": [{"index": index, "id": "call_%d_%d" % (played, index), "type": "function",
                                       "function": {"name": name, "arguments": json.dumps(arguments)}}]})
            chunk({}, "tool_calls" if calls else "stop")
            usage = {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}
            self.wfile.write(("data: " + json.dumps({"id": "chatcmpl-1", "object": "chat.completion.chunk", "choices": [],
                                                     "usage": usage}) + "\n\ndata: [DONE]\n\n").encode())
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            log({"at": time.time(), "aborted": played})
        self.close_connection = True


ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
