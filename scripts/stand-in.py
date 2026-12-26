#!/usr/bin/env python3
"""Answers in Claude's place, for tests. It reads the newest screen it was sent and picks a control by name.
usage: stand-in.py PORT STEPS.json   e.g. [["open_app","Settings"],["tap","Dark","change"],["finish","Done."]]"""
import http.server, json, re, sys
steps = json.load(open(sys.argv[2])); at = 0
class Claude(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        global at
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        last = body["messages"][-1]["content"]
        text = "\n".join(b.get("text") or b.get("content") or "" for b in last)
        if len(body["messages"]) == 1: at = 0
        step = steps[min(at, len(steps) - 1)]; at += 1
        def find(name):
            for n, kind, label in re.findall(r"^\[(\d+)\] (\w+) “(.*?)”", text, re.M):
                if label == name and kind != "StaticText": return int(n)
            for n, kind, label in re.findall(r"^\[(\d+)\] (\w+) “(.*?)”", text, re.M):
                if label.startswith(name): return int(n)
            return 999
        name = step[0]
        value = {"open_app": lambda: {"name": step[1]}, "tap": lambda: {"id": find(step[1]), "effect": step[2]}, "scroll": lambda: {"direction": step[1]},
                 "type": lambda: {"id": find(step[1]), "text": step[2], "submit": step[3]}, "ask_user": lambda: {"question": step[1]},
                 "finish": lambda: {"summary": step[1], "stay_in_app": len(step) > 2 and step[2]}}.get(name, lambda: {})()
        print(f"--- {len(body['messages'])} messages, key {'present' if self.headers.get('x-api-key') else 'missing'}\n{text[:1800]}\n>>> {name} {value}", flush=True)
        reply = json.dumps({"type": "message", "role": "assistant", "model": body["model"], "stop_reason": "tool_use", "usage": {"input_tokens": 1500, "output_tokens": 80},
            "content": [{"type": "thinking", "thinking": "", "signature": "test"}, {"type": "tool_use", "id": f"toolu_{len(body['messages'])}", "name": name, "input": value}]}).encode()
        self.send_response(200); self.send_header("content-type", "application/json"); self.send_header("content-length", str(len(reply))); self.end_headers(); self.wfile.write(reply)
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), Claude).serve_forever()
