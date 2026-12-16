# Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0).
"""A fake OpenCode server for the app's tests: `opencode_server.py serve --hostname H --port P`,
with OpenCode's password in OPENCODE_SERVER_PASSWORD. It records every request it takes in
$XDG_STATE_HOME/requests.jsonl and plays a turn for each prompt as OpenCode's event stream would:
a prompt that says "ask" reads a page after asking, one that says "fail" fails, one that says
"form" waits on a form, one with "ACTIONS:" and a JSON list of [action, resource] asks for them all
at once, as tools run together do, any other answers at once. Python 3.9's standard library alone."""
import base64
import json
import os
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PASSWORD = os.environ.get("OPENCODE_SERVER_PASSWORD", "")
RECORD = os.path.join(os.environ.get("XDG_STATE_HOME", "."), "requests.jsonl")
EVENTS = []
CHANGED = threading.Condition()
REPLIES = {}
COUNTER = [0]


def publish(event_type, data):
    with CHANGED:
        EVENTS.append({"type": event_type, "data": data})
        CHANGED.notify_all()


def record(entry):
    with open(RECORD, "a") as stream:
        stream.write(json.dumps(entry) + "\n")


def turn(session, text):
    message = "msg_%d" % len(EVENTS)
    base = {"sessionID": session, "assistantMessageID": message}
    publish("session.execution.started", {"sessionID": session})
    publish("session.reasoning.delta", dict(base, ordinal=0, delta="Thinking about it."))
    if "fail" in text:
        publish("session.execution.failed", {"sessionID": session, "error": {"message": "The model fell over."}})
        return
    if "ask" in text:
        call = "call_1"
        publish("session.tool.input.started", dict(base, id=call, name="webfetch"))
        publish("session.tool.called", dict(base, id=call, input={"url": "https://example.com"}))
        request = "per_1"
        event = threading.Event()
        REPLIES[request] = event
        REPLIES[request + ":told"] = True
        publish("permission.asked", {"id": request, "sessionID": session, "action": "webfetch",
                                     "resources": ["https://example.com"], "save": ["*"],
                                     "source": {"type": "tool", "messageID": message, "id": call}})
        event.wait(30)
        decision = REPLIES.pop(request + ":decision", "reject")
        publish("permission.replied", {"sessionID": session, "requestID": request, "reply": decision})
        if decision == "reject":
            publish("session.tool.failed", dict(base, id=call, error={"message": "The user rejected it."}))
        else:
            publish("session.tool.success", dict(base, id=call, content=[{"type": "text", "text": "Example Domain"}]))
    if "form" in text:
        event = REPLIES["frm_1"] = threading.Event()
        publish("form.created", {"form": {"id": "frm_1", "sessionID": session, "title": "Questions", "fields": []}})
        if not event.wait(30):
            return
        publish("form.cancelled", {"id": "frm_1", "sessionID": session})
    if "ACTIONS:" in text:
        waiting = []
        for index, (action, resource) in enumerate(json.loads(text.split("ACTIONS:")[1])):
            request = "per_%d" % index
            REPLIES[request] = threading.Event()
            waiting.append(request)
            call = "call_a%d" % index
            publish("session.tool.input.started", dict(base, id=call, name=action))
            publish("session.tool.called", dict(base, id=call, input={"command": resource} if action == "shell" else {"path": resource}))
            publish("permission.asked", {"id": request, "sessionID": session, "action": action, "resources": [resource],
                                         "source": {"type": "tool", "messageID": message, "id": call}})
        for request in waiting:
            if not REPLIES[request].wait(30):
                return
    publish("session.step.ended", dict(base, finish="stop", tokens={"input": 10, "output": 5, "reasoning": 7}))
    publish("session.text.delta", dict(base, ordinal=0, delta="Here is "))
    publish("session.text.delta", dict(base, ordinal=0, delta="the answer."))
    publish("session.execution.succeeded", {"sessionID": session})


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def authorized(self):
        expected = "Basic " + base64.b64encode(("opencode:" + PASSWORD).encode()).decode()
        if self.headers.get("Authorization") == expected:
            return True
        self.reply(401, {"message": "unauthorized"})
        return False

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(length) or b"{}") if length else {}

    def do_GET(self):
        if not self.authorized():
            return
        if self.path.startswith("/api/location"):
            return self.reply(200, {"data": {"directory": os.getcwd()}})
        if self.path.startswith("/api/event"):
            return self.stream()
        if self.path.endswith("/diff"):
            return self.reply(200, {"data": [{"file": "notes.md", "patch": "+x", "additions": 1, "deletions": 0, "status": "modified"}]})
        self.reply(404, {"message": "not found"})

    def do_POST(self):
        if not self.authorized():
            return
        body = self.body()
        record({"method": "POST", "path": self.path, "body": body})
        parts = self.path.split("/")
        if self.path == "/api/session":
            COUNTER[0] += 1
            return self.reply(200, {"data": {"id": "ses_fake%d" % COUNTER[0]}})
        if self.path.endswith("/prompt"):
            threading.Thread(target=turn, args=(parts[3], body.get("text", "")), daemon=True).start()
            return self.reply(200, {"data": {"id": "msg_user"}})
        if self.path.endswith("/agent") or self.path.endswith("/model") or "/revert/" in self.path or self.path.startswith("/api/vcs/init"):
            return self.reply(200, {"data": {}})
        if self.path.endswith("/interrupt"):
            publish("session.execution.interrupted", {"sessionID": parts[3]})
            return self.reply(200, {})
        if "/permission/" in self.path and self.path.endswith("/reply"):
            request = parts[5]
            REPLIES[request + ":decision"] = body.get("decision")
            event = REPLIES.get(request)
            if event:
                event.set()
                # The turns that ask one thing say themselves that it is answered.
                if request + ":told" not in REPLIES:
                    publish("permission.replied", {"sessionID": parts[3], "requestID": request, "reply": body.get("decision")})
            return self.reply(200, {})
        self.reply(404, {"message": "not found"})

    def do_DELETE(self):
        if not self.authorized():
            return
        record({"method": "DELETE", "path": self.path, "body": {}})
        event = REPLIES.get(self.path.split("/")[-1])
        if event:
            event.set()
        self.reply(200, {})

    def do_PATCH(self):
        if not self.authorized():
            return
        body = self.body()
        record({"method": "PATCH", "path": self.path, "body": body})
        self.reply(200, {"data": {}})

    def stream(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        with CHANGED:
            seen = len(EVENTS)
        try:
            self.wfile.write(b'data: {"type":"server.connected","data":{}}\n\n')
            self.wfile.flush()
            while True:
                with CHANGED:
                    while len(EVENTS) <= seen:
                        CHANGED.wait(1)
                        self.wfile.write(b": keepalive\n\n")
                        self.wfile.flush()
                    fresh = EVENTS[seen:]
                    seen = len(EVENTS)
                for event in fresh:
                    self.wfile.write(("data: " + json.dumps(event) + "\n\n").encode())
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            return


if __name__ == "__main__":
    arguments = sys.argv[1:]
    port = int(arguments[arguments.index("--port") + 1])
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
