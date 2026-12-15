"""A JSON API served with http.server in a background thread and exercised
with urllib.request: routing, query strings, POST bodies, status codes,
headers, errors, and a clean shutdown.
"""
import json
import threading
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer

NOTES = {}
NEXT = [1]
LOCK = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    server_version = "NotesAPI/1.0"

    def log_message(self, fmt, *args):
        pass

    def send_json(self, status, payload, extra=None):
        body = json.dumps(payload, sort_keys=True).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def route(self):
        url = urllib.parse.urlsplit(self.path)
        parts = [p for p in url.path.split("/") if p]
        return parts, urllib.parse.parse_qs(url.query)

    def do_GET(self):
        parts, query = self.route()
        if parts == ["health"]:
            return self.send_json(200, {"ok": True})
        if parts == ["notes"]:
            tag = query.get("tag", [None])[0]
            with LOCK:
                items = [n for n in NOTES.values() if tag is None or tag in n["tags"]]
            limit = int(query.get("limit", ["100"])[0])
            return self.send_json(200, {"notes": sorted(items, key=lambda n: n["id"])[:limit], "total": len(items)})
        if len(parts) == 2 and parts[0] == "notes":
            try:
                ident = int(parts[1])
            except ValueError:
                return self.send_json(400, {"error": f"bad id {parts[1]!r}"})
            with LOCK:
                note = NOTES.get(ident)
            if note is None:
                return self.send_json(404, {"error": f"note {ident} not found"})
            return self.send_json(200, note)
        self.send_json(404, {"error": f"no route for {url_path(self.path)}"})

    def do_POST(self):
        parts, _ = self.route()
        if parts != ["notes"]:
            return self.send_json(404, {"error": "no route"})
        length = int(self.headers.get("Content-Length", "0"))
        try:
            data = json.loads(self.rfile.read(length) or b"{}")
        except json.JSONDecodeError as e:
            return self.send_json(400, {"error": f"invalid JSON: {e.msg}"})
        text = data.get("text", "").strip()
        if not text:
            return self.send_json(422, {"error": "text is required"})
        with LOCK:
            ident = NEXT[0]
            NEXT[0] += 1
            note = {"id": ident, "text": text, "tags": sorted(set(data.get("tags", [])))}
            NOTES[ident] = note
        self.send_json(201, note, {"Location": f"/notes/{ident}"})

    def do_DELETE(self):
        parts, _ = self.route()
        if len(parts) == 2 and parts[0] == "notes" and parts[1].isdigit():
            with LOCK:
                note = NOTES.pop(int(parts[1]), None)
            if note:
                self.send_response(204)
                self.end_headers()
                return
        self.send_json(404, {"error": "not found"})


def url_path(p):
    return p.split("?")[0]


class Client:
    def __init__(self, base):
        self.base = base

    def call(self, method, path, payload=None, raw=None):
        data = raw if raw is not None else (json.dumps(payload).encode() if payload is not None else None)
        req = urllib.request.Request(self.base + path, data=data, method=method)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                body = resp.read()
                return resp.status, dict(resp.headers), json.loads(body) if body else None
        except urllib.error.HTTPError as e:
            return e.code, dict(e.headers), json.loads(e.read())


def main():
    server = HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    client = Client(f"http://127.0.0.1:{server.server_address[1]}")
    try:
        print("health:", client.call("GET", "/health")[2])
        for text, tags in [("buy milk", ["home"]), ("write report", ["work", "urgent"]),
                           ("call mom", ["home"]), ("fix bug 42", ["work"])]:
            status, headers, note = client.call("POST", "/notes", {"text": text, "tags": tags})
            print(status, headers.get("Location"), note)
        print("empty:", client.call("POST", "/notes", {"text": "  "})[::2])
        print("bad json:", client.call("POST", "/notes", raw=b"{nope")[::2])
        status, _, body = client.call("GET", "/notes?tag=home")
        print("home notes:", status, [n["text"] for n in body["notes"]], body["total"])
        print("limited:", [n["id"] for n in client.call("GET", "/notes?limit=2")[2]["notes"]])
        print("one:", client.call("GET", "/notes/2")[2])
        print("missing:", client.call("GET", "/notes/99")[::2])
        print("bad id:", client.call("GET", "/notes/abc")[::2])
        print("delete:", client.call("DELETE", "/notes/1")[0], client.call("DELETE", "/notes/1")[0])
        status, headers, body = client.call("GET", "/nowhere?x=1")
        print("unknown route:", status, body, headers.get("Content-Type"), headers.get("Server", "").split()[0])
        print("remaining:", sorted(NOTES))
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)
    print("stopped:", not thread.is_alive())


if __name__ == "__main__":
    main()
