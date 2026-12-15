from urllib.parse import (urlparse, urlsplit, urlunparse, urlunsplit, urljoin, urldefrag,
                          parse_qs, parse_qsl, urlencode, quote, quote_plus, quote_from_bytes,
                          unquote, unquote_plus, unquote_to_bytes)
import urllib.parse

u = urlparse("http://user:pw@Host.COM:8080/p/a;x?q=1&r=2#frag")
print(u)
print(u.scheme, u.netloc, u.path, u.params, u.query, u.fragment)
print(u.username, u.password, u.hostname, u.port, u.geturl())
s = urlsplit("https://[::1]:443/x?y")
print(s, s.hostname, s.port, s[1], len(s))
scheme, netloc, path, query, fragment = urlsplit("ftp://ftp.is.co.za/rfc/rfc1808.txt")
print(scheme, netloc, path, repr(query), repr(fragment))
print(urlsplit("mailto:a@b.c"), urlsplit("path/only?x#y"), urlsplit("//net/path"))
print(urlsplit("http://x.com:80").port, urlsplit("http://x.com").port)
try:
    urlsplit("http://x.com:abc").port
except ValueError as e:
    print("ValueError", e)
try:
    urlsplit("http://[::1/x")
except ValueError as e:
    print("ValueError", e)
print(urlunsplit(("http", "h", "/p", "q", "f")), urlunparse(("http", "h", "/p", "x", "q", "f")))
print(urlunsplit(urlsplit("HTTP://EXAMPLE.com/a?b#c")))
base = "http://a/b/c/d;p?q"
for r in ["g", "./g", "g/", "/g", "//g", "?y", "g?y", "#s", "../g", "../../g", "../../../g", "g;x", "", ".", "..", "http:g", "https://other/x"]:
    print(repr(r), urljoin(base, r))
print(urldefrag("http://x/y#frag"), urldefrag("http://x/y").url)
print(quote("a b/c"), quote("a b/c", safe=""), quote("ñandú"), quote(b"\x00\xff/"), quote_plus("a b&c=d"))
print(quote_from_bytes(b"a b"), unquote("a%20b%E2%82%AC"), unquote_plus("a+b%2B"), unquote_to_bytes("%41%zz"))
print(unquote(b"%41%42"), unquote("%C3"), unquote("%zz%4"))
print(parse_qs("a=1&a=2&b="), parse_qs("a=1&b=", keep_blank_values=True), parse_qsl("x=%20y+z&&c=3"))
print(urlencode({"a": 1, "b": "x y", "c": "ñ"}), urlencode([("a", "1"), ("b", b"z z")]))
print(urlencode({"k": ["1", "2"]}, doseq=True), urlencode({"k": ["1", "2"]}))
print(urlencode({"a b": "c d"}, quote_via=quote))
print(urllib.parse.urlparse("http://x/y").hostname, urllib.parse.quote("~x y"))
