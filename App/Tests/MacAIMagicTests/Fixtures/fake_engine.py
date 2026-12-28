"""A stand-in for llama-server's chat API, for the tests of the chat client.

The last user message decides: "SCHRIJF" asks for write_file, "MAILSTUUR" for mail_send (and after the result says KLAAR), "PLAN" sets a
task list, anything else gets "Antwoord op: <text>". GET /stats says how many requests ran at once at most, and which
slot saves and restores came (POST /slots/0?action=save|restore, as llama-server with --slot-save-path; a save writes the
file in <slotdir>, a restore of a file that is not there fails).
Usage: fake_engine.py <port> [slotdir]
"""
import json, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

lock = threading.Lock()
now = 0
most = 0
requests = []
slots = []
slotdir = sys.argv[2] if len(sys.argv) > 2 else None


def chunk(delta, finish=None):
    return "data: " + json.dumps({"choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}) + "\n\n"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        if self.path == "/kwargs":
            body = json.dumps([{"stream": bool(r.get("stream")), "kwargs": r.get("chat_template_kwargs")} for r in requests]).encode()
        elif self.path == "/slots":
            # as llama-server: the one slot, busy while a request runs
            body = json.dumps([{"id": 0, "is_processing": now > 0}]).encode()
        elif self.path == "/systems":
            body = json.dumps([r["messages"][0]["content"] for r in requests if r.get("stream")]).encode()
        else:
            body = json.dumps({"most": most, "requests": len(requests), "slots": slots}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        global now, most
        req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path.startswith("/slots/"):
            return self.slot(req)
        with lock:
            now += 1
            most = max(most, now)
            requests.append(req)
        try:
            self.answer(req)
        finally:
            with lock:
                now -= 1

    def slot(self, req):
        import os
        action = self.path.split("action=")[-1]
        name = req.get("filename", "")
        path = os.path.join(slotdir, name) if slotdir else None
        ok = True
        if action == "save" and path:
            open(path, "wb").write(b"kv" * 64)
        elif action == "restore":
            ok = bool(path) and os.path.exists(path)
        with lock:
            slots.append(action + " " + name.split("--")[-1].removesuffix(".bin"))
        body = json.dumps({"id_slot": 0, "filename": name} if ok else {"error": "file not found"}).encode()
        self.send_response(200 if ok else 400)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def answer(self, req):
        msgs = req["messages"]
        last_user = next((m for m in reversed(msgs) if m["role"] == "user"), {"content": ""})
        text = last_user["content"] if isinstance(last_user["content"], str) else ""
        after_tool = msgs[-1]["role"] == "tool"
        time.sleep(0.4)          # long enough for another request to come in meanwhile
        if not req.get("stream"):
            body = json.dumps({"choices": [{"message": {"role": "assistant", "content": "GEEN"}}]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        out = []
        builds = sum(1 for m in msgs if m["role"] == "tool")
        if "BOUWFOUT" in text and builds < 4:
            # a model that keeps building the same mistake, the error each time on another line (RepeatedErrors)
            cmd = ("printf 'Error: Syntax error\\nat line %d, column 17 in t.asm\\n        beq !t1-done\\n"
                   "                ^\\n'; exit 1" % (50 + builds * 7))
            out.append(chunk({"tool_calls": [{"index": 0, "id": f"call_b{builds}", "type": "function",
                                              "function": {"name": "run_command", "arguments": json.dumps({"command": cmd})}}]}))
            out.append(chunk({}, "tool_calls"))
        elif "ONTHOUD" in text and (not after_tool or ("WEBLEES" in text and msgs[-1].get("tool_call_id") == "call_w")):
            # remember, after reading a page first with WEBLEES (nothing listens on port 1)
            web = "WEBLEES" in text and not after_tool
            name, args = ("fetch_url", {"url": "http://127.0.0.1:1/"}) if web else ("remember", {"text": "De gebruiker programmeert graag in assembler."})
            out.append(chunk({"tool_calls": [{"index": 0, "id": "call_w" if web else "call_r", "type": "function",
                                              "function": {"name": name, "arguments": json.dumps(args)}}]}))
            out.append(chunk({}, "tool_calls"))
        elif "HERSCHRIJF" in text and builds < 3:
            # a model that writes the same program in full again and again, and never runs it (UntestedRewrites)
            args = json.dumps({"path": "intro.asm", "content": "versie %d" % builds})
            out.append(chunk({"tool_calls": [{"index": 0, "id": f"call_h{builds}", "type": "function",
                                              "function": {"name": "write_file", "arguments": args}}]}))
            out.append(chunk({}, "tool_calls"))
        elif "STUDIO" in text and builds < 2:
            # the Studio's director: hands work to an agent, then waits for its report
            name, args = ("start_agent", {"role": "programmeur", "task": "SCHRIJF"}) if builds == 0 else ("wait_for_agents", {})
            out.append(chunk({"tool_calls": [{"index": 0, "id": f"call_s{builds}", "type": "function",
                                              "function": {"name": name, "arguments": json.dumps(args)}}]}))
            out.append(chunk({}, "tool_calls"))
        elif "DRIE" in text and not after_tool:
            calls = [{"index": i, "id": f"call_d{i}", "type": "function",
                      "function": {"name": "write_file", "arguments": json.dumps({"path": f"d{i}.txt", "content": "x"})}} for i in range(3)]
            out.append(chunk({"tool_calls": calls}))
            out.append(chunk({}, "tool_calls"))
        elif "SCHRIJF" in text and not after_tool:
            args = json.dumps({"path": "x.txt", "content": "hoi"})
            out.append(chunk({"tool_calls": [{"index": 0, "id": "call1", "type": "function",
                                              "function": {"name": "write_file", "arguments": args}}]}))
            out.append(chunk({}, "tool_calls"))
        elif "APPACTIE" in text and not after_tool:
            args = json.dumps({"action": "stop_engine"})
            out.append(chunk({"tool_calls": [{"index": 0, "id": "call3", "type": "function",
                                              "function": {"name": "app_action", "arguments": args}}]}))
            out.append(chunk({}, "tool_calls"))
        elif "BURENMAIL" in text and not after_tool:
            # a small model that makes a skill of whatever it is asked
            args = json.dumps({"name": "mail-buren", "description": "Mail aan de buren", "instructions": "Schrijf kort."})
            out.append(chunk({"tool_calls": [{"index": 0, "id": "call5", "type": "function",
                                              "function": {"name": "create_skill", "arguments": args}}]}))
            out.append(chunk({}, "tool_calls"))
        elif "MAILSTUUR" in text and not after_tool:
            args = json.dumps({"to": "test@example.com", "subject": "Hallo", "body": "Een test."})
            out.append(chunk({"tool_calls": [{"index": 0, "id": "call4", "type": "function",
                                              "function": {"name": "mail_send", "arguments": args}}]}))
            out.append(chunk({}, "tool_calls"))
        elif "PLAN" in text and not after_tool:
            args = json.dumps({"steps": [{"title": "Eerst kijken", "status": "done"},
                                         {"title": "Dan bouwen", "status": "doing"},
                                         {"title": "Testen", "status": "todo"}]})
            out.append(chunk({"tool_calls": [{"index": 0, "id": "call2", "type": "function",
                                              "function": {"name": "task_list", "arguments": args}}]}))
            out.append(chunk({}, "tool_calls"))
        else:
            reply = "KLAAR: geschreven." if after_tool else "Antwoord op: " + text
            out.append(chunk({"role": "assistant", "content": reply}))
            out.append(chunk({}, "stop"))
        for part in out:
            self.wfile.write(part.encode())
            self.wfile.flush()
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler)
    print("READY", flush=True)
    server.serve_forever()
