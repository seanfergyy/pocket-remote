"""Loopback integration test. Demo mode never controls apps or captures a display."""
import http.client
import json
import pathlib
import subprocess
import os
import select

root = pathlib.Path(__file__).resolve().parents[1]
executable = root / "Mac/.build" / os.getenv("CONFIG", "debug") / "Remote"
server = subprocess.Popen([executable, "--demo"], stdout=subprocess.PIPE, text=True)
try:
    assert select.select([server.stdout], [], [], 10)[0], "server startup timed out"
    port, token = server.stdout.readline().strip().split()

    def call(path, expected=200, body=None, key=token, method=None):
        conn = http.client.HTTPConnection("127.0.0.1", int(port), timeout=4)
        headers = {"Authorization": "Bearer " + key} if key else {}
        conn.request(method or ("GET" if body is None else "POST"), path, body, headers)
        reply = conn.getresponse()
        data = reply.read()
        assert reply.status == expected, (reply.status, data[:80])
        assert reply.getheader("Cache-Control") == "no-store"
        conn.close()
        return data

    for path in ("/command", "/input", "/frame", "/status", "/stop", "/voice-ticket", "/voice-standby", "/voice"):
        call(path, 401, key="")
        call(path, 401, key="wrong", body="{}")
    call("/pair", 401, json.dumps(dict(code="wrong", name="Test")), key="")
    call("/pair", 400, "{}", key="")
    assert b"demo" in call("/pair", body=json.dumps(dict(code="de-mo", name="Test")), key="")
    call("/pair", 401, key="")
    call("/command", 404)
    call("/frame", 404, body="{}")
    call("/bogus", 404)
    call("/command", 413, "x" * 9000)
    for body in ("{", "{}", '{"instruction":44}'):
        call("/command", 400, body)
    for instruction in (" ", "abc\ndef", "abc\x00", "a" * 1001, "💡" * 501):
        call("/command", 400, json.dumps(dict(instruction=instruction)))
    for event in ({"type": "click", "x": 0.5, "y": 1}, {"type": "text", "text": "Hi 📓"}, {"type": "text", "text": "👨\u200d👩\u200d👧 می\u200cخواهم"},
                  {"type": "key", "key": "return"}, {"type": "key", "key": "c", "command": True},
                  {"type": "scroll", "x": 0, "y": 0, "dx": 0, "dy": -40},
                  {"type": "drag", "x": 0, "y": 0, "toX": 1, "toY": 1}):
        assert b"received" in call("/input", body=json.dumps(event))
    for event in ({"type": "click", "x": 1.2, "y": 0}, {"type": "click", "x": 0}, {"type": "key", "key": "c"},
                  {"type": "key", "key": "f12"}, {"type": "text", "text": "a\nb"}, {"type": "shell"},
                  {"type": "scroll", "x": 0, "y": 0, "dx": 0, "dy": 9000}):
        call("/input", 400, json.dumps(event))
    assert b"ready" in call("/status")
    assert b"received" in call("/command", body=json.dumps(dict(instruction="Open Notes 📓")))
    assert b"received" in call("/status")
    assert call("/frame").startswith(b"\xff\xd8")
    # The same request sent again answers without running twice.
    before = call("/status")
    same = json.dumps(dict(instruction="Once", id="6F9619FF-8B86-D011-B42D-00C04FC964FF"))
    first = call("/command", body=same)
    after = call("/status")
    assert after != before
    assert call("/command", body=same) == first and call("/status") == after
    call("/command", 400, json.dumps(dict(instruction="Other", id="6F9619FF-8B86-D011-B42D-00C04FC964FF")))
    call("/command", body=json.dumps(dict(instruction="Once", id="6F9619FF-8B86-D011-B42D-00C04FC964F0")))
    assert call("/status") != after
    assert b"stopped" in call("/stop", body="{}")
    assert b"ready" in call("/status")
    print("Loopback auth, routing, validation, demo state and JPEG checks passed.")
finally:
    server.terminate()
    server.wait(timeout=5)
