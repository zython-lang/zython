"""A micro web framework exercised through a test client (no sockets):
route decorators with typed path parameters, request/response objects,
middleware, error handlers, sessions in signed cookies (hmac), JSON bodies,
query strings and form data, and an in-memory "database".
"""
import base64
import hashlib
import hmac
import json
import re
from urllib.parse import parse_qs, urlencode, urlsplit

SECRET = b"not-so-secret"


class HTTPError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


class Request:
    def __init__(self, method, url, body=b"", headers=None, cookies=None):
        parts = urlsplit(url)
        self.method = method
        self.path = parts.path
        self.args = {k: v[-1] for k, v in parse_qs(parts.query).items()}
        self.body = body
        self.headers = {k.lower(): v for k, v in (headers or {}).items()}
        self.cookies = dict(cookies or {})
        self.params = {}

    @property
    def json(self):
        if self.headers.get("content-type") != "application/json":
            raise HTTPError(415, "expected JSON")
        try:
            return json.loads(self.body or b"null")
        except json.JSONDecodeError:
            raise HTTPError(400, "invalid JSON") from None

    @property
    def form(self):
        return {k: v[-1] for k, v in parse_qs(self.body.decode()).items()}


class Response:
    def __init__(self, body="", status=200, headers=None):
        if isinstance(body, (dict, list)):
            body = json.dumps(body, sort_keys=True)
            headers = {"Content-Type": "application/json", **(headers or {})}
        self.body = body
        self.status = status
        self.headers = {"Content-Type": "text/plain", **(headers or {})}
        self.cookies = {}

    def set_cookie(self, name, value):
        self.cookies[name] = value


def sign(data):
    raw = base64.urlsafe_b64encode(json.dumps(data, sort_keys=True).encode()).decode()
    mac = hmac.new(SECRET, raw.encode(), hashlib.sha256).hexdigest()[:16]
    return f"{raw}.{mac}"


def unsign(cookie):
    try:
        raw, mac = cookie.rsplit(".", 1)
    except ValueError:
        return None
    good = hmac.new(SECRET, raw.encode(), hashlib.sha256).hexdigest()[:16]
    if not hmac.compare_digest(mac, good):
        return None
    return json.loads(base64.urlsafe_b64decode(raw.encode()))


class App:
    CONVERTERS = {"int": (r"\d+", int), "str": (r"[^/]+", str), "slug": (r"[a-z0-9-]+", str)}

    def __init__(self):
        self.routes = []
        self.middleware = []
        self.error_handlers = {}

    def route(self, pattern, methods=("GET",)):
        names = []

        def repl(m):
            kind, name = m.group(1) or "str", m.group(2)
            regex, conv = self.CONVERTERS[kind]
            names.append((name, conv))
            return f"(?P<{name}>{regex})"

        regex = re.compile("^" + re.sub(r"<(?:(\w+):)?(\w+)>", repl, pattern) + "$")

        def decorate(fn):
            self.routes.append((regex, set(methods), names, fn))
            return fn
        return decorate

    def use(self, mw):
        self.middleware.append(mw)
        return mw

    def errorhandler(self, status):
        def decorate(fn):
            self.error_handlers[status] = fn
            return fn
        return decorate

    def dispatch(self, req):
        allowed = set()
        for regex, methods, names, fn in self.routes:
            m = regex.match(req.path)
            if not m:
                continue
            if req.method not in methods:
                allowed |= methods
                continue
            req.params = {name: conv(m.group(name)) for name, conv in names}
            result = fn(req, **req.params)
            if isinstance(result, tuple):
                return Response(*result)
            return result if isinstance(result, Response) else Response(result)
        if allowed:
            raise HTTPError(405, f"use {', '.join(sorted(allowed))}")
        raise HTTPError(404, f"{req.path} not found")

    def handle(self, req):
        handler = self.dispatch
        for mw in reversed(self.middleware):
            handler = (lambda mw, nxt: lambda r: mw(r, nxt))(mw, handler)
        try:
            return handler(req)
        except HTTPError as e:
            fn = self.error_handlers.get(e.status)
            return fn(req, e) if fn else Response(str(e), e.status)


app = App()
DB = {"posts": {}, "next": 1, "log": []}


@app.use
def logger(req, nxt):
    resp = nxt(req)
    DB["log"].append(f"{req.method} {req.path} -> {resp.status}")
    return resp


@app.use
def session(req, nxt):
    req.session = unsign(req.cookies.get("session", "")) or {}
    before = dict(req.session)
    resp = nxt(req)
    if req.session != before:
        resp.set_cookie("session", sign(req.session))
    return resp


@app.errorhandler(404)
def not_found(req, e):
    return Response({"error": str(e)}, 404)


@app.route("/")
def index(req):
    visits = req.session.get("visits", 0) + 1
    req.session["visits"] = visits
    return f"hello, visit #{visits}"


@app.route("/login", methods=("POST",))
def login(req):
    form = req.form
    if form.get("user") == "admin" and form.get("pw") == "letmein":
        req.session["user"] = "admin"
        return "welcome"
    return "bad credentials", 401


@app.route("/posts", methods=("GET", "POST"))
def posts(req):
    if req.method == "POST":
        if req.session.get("user") != "admin":
            raise HTTPError(403, "login required")
        data = req.json
        if not isinstance(data, dict) or not data.get("title"):
            raise HTTPError(422, "title required")
        ident = DB["next"]
        DB["next"] += 1
        slug = re.sub(r"[^a-z0-9]+", "-", data["title"].lower()).strip("-")
        DB["posts"][ident] = {"id": ident, "title": data["title"], "slug": slug, "tags": data.get("tags", [])}
        return Response(DB["posts"][ident], 201, {"Location": f"/posts/{ident}"})
    tag = req.args.get("tag")
    items = [p for p in DB["posts"].values() if tag is None or tag in p["tags"]]
    return {"count": len(items), "items": items}


@app.route("/posts/<int:ident>")
def post(req, ident):
    if ident not in DB["posts"]:
        raise HTTPError(404, f"post {ident} not found")
    return DB["posts"][ident]


@app.route("/by-slug/<slug:slug>")
def by_slug(req, slug):
    for p in DB["posts"].values():
        if p["slug"] == slug:
            return p
    raise HTTPError(404, f"no post {slug!r}")


class Client:
    def __init__(self, app):
        self.app = app
        self.cookies = {}

    def request(self, method, url, json_body=None, form=None):
        headers, body = {}, b""
        if json_body is not None:
            headers["Content-Type"] = "application/json"
            body = json_body if isinstance(json_body, bytes) else json.dumps(json_body).encode()
        elif form is not None:
            body = urlencode(form).encode()
        resp = self.app.handle(Request(method, url, body, headers, self.cookies))
        self.cookies.update(resp.cookies)
        return resp


def main():
    c = Client(app)
    for method, url, kw in [
        ("GET", "/", {}), ("GET", "/", {}),
        ("POST", "/posts", {"json_body": {"title": "Hi"}}),
        ("POST", "/login", {"form": {"user": "admin", "pw": "nope"}}),
        ("POST", "/login", {"form": {"user": "admin", "pw": "letmein"}}),
        ("POST", "/posts", {"json_body": {"title": "Zython 0.1 released!", "tags": ["news", "release"]}}),
        ("POST", "/posts", {"json_body": {"title": "Fast loops in Python", "tags": ["perf"]}}),
        ("POST", "/posts", {"json_body": {"tags": []}}),
        ("POST", "/posts", {"json_body": b"{broken"}),
        ("GET", "/posts?tag=news", {}),
        ("GET", "/posts/2", {}),
        ("GET", "/posts/9", {}),
        ("GET", "/by-slug/fast-loops-in-python", {}),
        ("GET", "/by-slug/Bad_Slug", {}),
        ("DELETE", "/posts", {}),
        ("GET", "/", {}),
    ]:
        r = c.request(method, url, **kw)
        loc = r.headers.get("Location", "")
        print(f"{method:<6} {url:<30} {r.status} {r.headers['Content-Type']:<16} {loc:<9} {r.body}")
    print("session:", unsign(c.cookies["session"]))
    tampered = c.cookies["session"][:-1] + ("0" if c.cookies["session"][-1] != "0" else "1")
    print("tampered cookie accepted:", unsign(tampered) is not None)
    print("log:", DB["log"])


if __name__ == "__main__":
    main()
