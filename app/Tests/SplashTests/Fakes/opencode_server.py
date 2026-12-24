# Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0).
"""A fake OpenCode server for the app's tests: `opencode_server.py serve --hostname H --port P`,
with OpenCode's password in OPENCODE_SERVER_PASSWORD. It records every request it takes in
$XDG_STATE_HOME/requests.jsonl and plays a turn for each prompt as OpenCode's event stream would,
in the order and with the answers the real one (2.5.0) was seen to give:

- a prompt that says "ask" reads a page after asking, one that says "fail" fails, one that says
  "form" waits on a form, any other answers at once;
- one with "ACTIONS:" and a JSON list of [action, resource] asks for them all at once, as tools run
  together do;
- one with "STEPS:" and a JSON list of steps plays them in order, each a call of the model's:
  {"say": text, "tools": [[action, resource], ...], "takes": seconds, "workdir": folder,
  "outside": folder, "quiet": true}. Each tool asks before it runs, unless the step is quiet; with
  "outside", it asks about that folder first, as OpenCode does of a folder outside the project's.

A question answered no stops the turn; answered no with a message, the tool fails with the message
and the turn goes on. A prompt sent while a turn runs waits in the session's inbox, and is
delivered before the model's next call: the fake then says "Read: " and its text. Python 3.9's
standard library alone."""
import base64
import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PASSWORD = os.environ.get("OPENCODE_SERVER_PASSWORD", "")
RECORD = os.path.join(os.environ.get("XDG_STATE_HOME", "."), "requests.jsonl")
EVENTS = []
CHANGED = threading.Condition()
REPLIES = {}
COUNTER = [0]
ASKED = [0]
# The questions whose turn says itself that each is answered.
TOLD = set()
# The sessions whose turn runs, and what was sent to each meanwhile: (id, text).
RUNNING = set()
INBOX = {}
# How many turns each session has begun: one that was stopped plays no more of itself into the next.
TURNS = {}


def runs(session, played):
    return session in RUNNING and TURNS.get(session) == played


def publish(event_type, data):
    with CHANGED:
        EVENTS.append({"type": event_type, "data": data})
        CHANGED.notify_all()


def record(entry):
    with open(RECORD, "a") as stream:
        stream.write(json.dumps(entry) + "\n")


def say(base, text, pieces=1):
    publish("session.text.started", dict(base, ordinal=0))
    size = max(1, len(text) // pieces)
    for start in range(0, len(text), size):
        publish("session.text.delta", dict(base, ordinal=0, delta=text[start:start + size]))
    publish("session.text.ended", dict(base, ordinal=0, text=text))


def ask(session, message, call, action, resources, told=False):
    """Asks, and waits for the answer: the decision, and the message a no came with."""
    ASKED[0] += 1
    request = "per_1" if told else "per_s%d" % ASKED[0]
    event = threading.Event()
    REPLIES[request] = event
    TOLD.add(request)
    publish("permission.asked", {"id": request, "sessionID": session, "action": action, "resources": resources, "save": ["*"],
                                 "source": {"type": "tool", "messageID": message, "id": call}})
    # Until it is answered, or the turn is stopped.
    waited, played = 0, TURNS.get(session)
    while not event.wait(0.05):
        waited += 0.05
        if not runs(session, played) or waited > 30:
            return None, None
    decision = REPLIES.pop(request + ":decision", "reject")
    publish("permission.replied", {"sessionID": session, "requestID": request, "reply": decision})
    return decision, REPLIES.pop(request + ":message", None)


def refused(session, base, call, note):
    """A tool the user said no to: with a message it fails with it; with none the turn stops. Whether the turn goes on."""
    if note:
        publish("session.tool.failed", dict(base, id=call, error={"type": "permission.rejected", "message": note}))
        return True
    publish("session.tool.failed", dict(base, id=call, error={"type": "aborted", "message": "The user declined this tool call"}))
    stop(session, "session.execution.interrupted", {"sessionID": session, "reason": "user"})
    return False


def stop(session, event, data):
    with CHANGED:
        RUNNING.discard(session)
    publish(event, data)


def deliver(session):
    """What was sent as the turn ran, delivered as before the model's next call."""
    with CHANGED:
        waiting = INBOX.pop(session, [])
    for identifier, text in waiting:
        publish("session.inbox.delivered", {"sessionID": session, "inboxID": identifier})
    return [text for _, text in waiting]


def finish(session):
    """Ends the turn once nothing sent meanwhile is unread."""
    number = 0
    while True:
        for text in deliver(session):
            base = {"sessionID": session, "assistantMessageID": "msg_read%d" % number}
            number += 1
            publish("session.step.started", base)
            say(base, "Read: " + text)
            publish("session.step.ended", dict(base, finish="stop", tokens={"input": 10, "output": 5, "reasoning": 0}))
        with CHANGED:
            if not INBOX.get(session):
                RUNNING.discard(session)
                break
    publish("session.execution.succeeded", {"sessionID": session})


def turn(session, text, first):
    message = "msg_%d" % len(EVENTS)
    base = {"sessionID": session, "assistantMessageID": message}
    publish("session.inbox.enqueued", {"sessionID": session, "inboxID": first, "item": {"type": "user", "payload": {"text": text}, "delivery": "steer"}})
    publish("session.execution.started", {"sessionID": session})
    publish("session.inbox.delivered", {"sessionID": session, "inboxID": first})
    if "STEPS:" in text:
        return steps(session, json.loads(text.split("STEPS:")[1]))
    publish("session.reasoning.started", dict(base, ordinal=0))
    publish("session.reasoning.delta", dict(base, ordinal=0, delta="Thinking about it."))
    if "fail" in text:
        return stop(session, "session.execution.failed", {"sessionID": session, "error": {"message": "The model fell over."}})
    if "ask" in text:
        call = "call_1"
        publish("session.tool.input.started", dict(base, id=call, name="webfetch"))
        publish("session.tool.called", dict(base, id=call, input={"url": "https://example.com"}))
        decision, note = ask(session, message, call, "webfetch", ["https://example.com"], told=True)
        if decision is None:
            return
        if decision == "reject":
            if not refused(session, base, call, note):
                return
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
    say(base, "Here is the answer.", pieces=2)
    finish(session)


def steps(session, played):
    turn = TURNS.get(session)
    for index, step in enumerate(played):
        if not runs(session, turn):
            return
        message = "msg_step%d" % index
        base = {"sessionID": session, "assistantMessageID": message}
        publish("session.step.started", base)
        if step.get("think"):
            publish("session.reasoning.started", dict(base, ordinal=0))
            publish("session.reasoning.delta", dict(base, ordinal=0, delta=step["think"]))
        if step.get("say"):
            say(base, step["say"], pieces=2)
        calls = []
        for number, (action, resource) in enumerate(step.get("tools", [])):
            call = "call_%d_%d" % (index, number)
            given = {"command": resource} if action == "shell" else {"path": resource}
            if step.get("workdir"):
                given["workdir"] = step["workdir"]
            publish("session.tool.input.started", dict(base, id=call, name=action))
            publish("session.tool.called", dict(base, id=call, input=given))
            calls.append((call, action, resource))
        for call, action, resource in calls:
            if not step.get("quiet"):
                asked = ([("external_directory", [step["outside"] + "/*"])] if step.get("outside") else []) + [(action, [resource])]
                goes = True
                for kind, resources in asked:
                    decision, note = ask(session, message, call, kind, resources)
                    if decision is None:
                        return
                    if decision == "reject":
                        if not refused(session, base, call, note):
                            return
                        goes = False
                        break
                if not goes:
                    continue
            time.sleep(step.get("takes", 0))
            if not runs(session, turn):
                return
            publish("session.tool.success", dict(base, id=call, content=[{"type": "text", "text": resource + " ran"}]))
        publish("session.step.ended", dict(base, finish="tool-calls" if calls else "stop", tokens={"input": 10, "output": 5, "reasoning": 3}))
        # What was sent meanwhile reaches the model before its next call.
        for number, text in enumerate(deliver(session)):
            read = {"sessionID": session, "assistantMessageID": "msg_step%d_read%d" % (index, number)}
            publish("session.step.started", read)
            say(read, "Read: " + text)
            publish("session.step.ended", dict(read, finish="stop", tokens={"input": 10, "output": 5, "reasoning": 0}))
    finish(session)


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
            session, text = parts[3], body.get("text", "")
            with CHANGED:
                running = session in RUNNING
                if running:
                    identifier = "msg_sent%d" % len(EVENTS)
                    INBOX.setdefault(session, []).append((identifier, text))
                else:
                    RUNNING.add(session)
                    TURNS[session] = TURNS.get(session, 0) + 1
                    # A message of its own each turn, as OpenCode's are: the first as the tests name it.
                    identifier = "msg_user" if TURNS[session] == 1 else "msg_user%d" % TURNS[session]
            if running:
                publish("session.inbox.enqueued", {"sessionID": session, "inboxID": identifier,
                                                   "item": {"type": "user", "payload": {"text": text}, "delivery": body.get("delivery", "steer")}})
            else:
                threading.Thread(target=turn, args=(session, text, identifier), daemon=True).start()
            return self.reply(200, {"data": {"id": identifier}})
        if self.path.endswith("/agent") or self.path.endswith("/model") or "/revert/" in self.path or self.path.startswith("/api/vcs/init"):
            return self.reply(200, {"data": {}})
        if self.path.endswith("/interrupt"):
            stop(parts[3], "session.execution.interrupted", {"sessionID": parts[3], "reason": "user"})
            return self.reply(200, {})
        if "/permission/" in self.path and self.path.endswith("/reply"):
            request = parts[5]
            REPLIES[request + ":decision"] = body.get("decision")
            REPLIES[request + ":message"] = body.get("message")
            event = REPLIES.get(request)
            if event:
                event.set()
                # Of the questions asked all at once, the server says that each is answered.
                if request not in TOLD:
                    publish("permission.replied", {"sessionID": parts[3], "requestID": request, "reply": body.get("decision")})
            return self.reply(200, {})
        self.reply(404, {"message": "not found"})

    def do_DELETE(self):
        if not self.authorized():
            return
        record({"method": "DELETE", "path": self.path, "body": {}})
        parts = self.path.split("/")
        if "/inbox/" in self.path:
            with CHANGED:
                INBOX[parts[3]] = [item for item in INBOX.get(parts[3], []) if item[0] != parts[5]]
            return self.reply(200, {})
        event = REPLIES.get(parts[-1])
        if event:
            event.set()
        self.reply(200, {})

    def do_PATCH(self):
        if not self.authorized():
            return
        body = self.body()
        record({"method": "PATCH", "path": self.path, "body": body})
        self.reply(200, {"data": {}})

    def do_PUT(self):
        if not self.authorized():
            return
        body = self.body()
        record({"method": "PUT", "path": self.path, "body": body})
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
