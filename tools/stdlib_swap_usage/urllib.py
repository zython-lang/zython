import io
import urllib.error
import urllib.response
import urllib.parse
from urllib.error import ContentTooShortError, HTTPError, URLError
from urllib.response import addinfourl

e = URLError("boom")
print(e.reason, str(e), repr(e))
e2 = URLError(OSError(111, "refused"))
print(e2.reason.errno, str(e2))
c = ContentTooShortError("short", b"ab")
print(c.content, str(c))
fp = io.BytesIO(b"not found body")
h = HTTPError("http://example.org/x", 404, "Not Found", {"Content-Type": "text/plain"}, fp)
print(h.code, h.reason, h.url, str(h), repr(h))
print(h.getcode(), h.geturl(), h.headers["Content-Type"])
print(h.read())
print(isinstance(h, URLError), isinstance(h, OSError))
r = addinfourl(io.BytesIO(b"abc\ndef"), {"A": "b"}, "http://x/", 200)
print(r.status, r.url, r.read(), r.info()["A"])
print(urllib.parse.quote("a b"))
