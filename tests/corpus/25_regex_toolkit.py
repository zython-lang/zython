"""Regular expressions in real use: validating form input, extracting
structured data from free text, redacting secrets, a lexer driven by a
master pattern, and transforming text with replacement functions.
"""
import re

EMAIL = re.compile(r"^[\w.+-]+@(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}$")
PHONE = re.compile(r"""
    ^\s*
    (?:\+(?P<country>\d{1,3})[\s.-]?)?      # country code
    \(?(?P<area>\d{2,4})\)?[\s.-]?           # area
    (?P<first>\d{3,4})[\s.-]?(?P<last>\d{4})
    \s*$
""", re.VERBOSE)
PASSWORD = re.compile(r"^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)(?=.*[^\w\s]).{10,}$")
DATE = re.compile(r"\b(?P<y>\d{4})-(?P<m>0[1-9]|1[0-2])-(?P<d>0[1-9]|[12]\d|3[01])\b")
URL = re.compile(r"https?://(?P<host>[\w.-]+)(?::(?P<port>\d+))?(?P<path>/[^\s?#]*)?(?:\?(?P<query>[^\s#]*))?")
MONEY = re.compile(r"(?<![\w.])\$(\d{1,3}(?:,\d{3})*|\d+)(?:\.(\d{2}))?(?![\d,])")
SECRET = re.compile(r"(?i)\b(api[_-]?key|token|password)\s*[:=]\s*(['\"]?)([^\s'\"]+)\2")

TEXT = """Meeting on 2026-03-14 with alice@example.com and Bob <bob.smith+work@mail.co.uk>.
Budget: $12,500.00 approved, $99 pending, not $1,23 or $.5; see https://intranet.local:8443/docs/q1?rev=7#top
and http://example.org/a/b. Old date 2026-13-40 is invalid; 1999-12-31 is fine.
config: API_KEY = "sk-live-abc123" token: t0k3n password='hunter2'
"""

TOKEN_SPEC = [
    ("NUMBER", r"\d+(?:\.\d*)?(?:[eE][+-]?\d+)?"),
    ("STRING", r'"(?:\\.|[^"\\])*"'),
    ("ID", r"[A-Za-z_]\w*"),
    ("OP", r"==|!=|<=|>=|&&|\|\||[-+*/%<>=!(){};,]"),
    ("NEWLINE", r"\n"),
    ("SKIP", r"[ \t]+|//[^\n]*"),
    ("MISMATCH", r"."),
]
MASTER = re.compile("|".join(f"(?P<{name}>{pat})" for name, pat in TOKEN_SPEC))
KEYWORDS = {"if", "else", "while", "return", "fn"}


def lex(code):
    line, line_start = 1, 0
    for m in MASTER.finditer(code):
        kind, value = m.lastgroup, m.group()
        col = m.start() - line_start + 1
        if kind == "NEWLINE":
            line, line_start = line + 1, m.end()
            continue
        if kind == "SKIP":
            continue
        if kind == "MISMATCH":
            yield ("ERROR", value, line, col)
            continue
        if kind == "ID" and value in KEYWORDS:
            kind = value.upper()
        yield (kind, value, line, col)


def camel_to_snake(name):
    s = re.sub(r"(.)([A-Z][a-z]+)", r"\1_\2", name)
    return re.sub(r"([a-z0-9])([A-Z])", r"\1_\2", s).lower()


def snake_to_camel(name):
    return re.sub(r"_([a-z0-9])", lambda m: m.group(1).upper(), name)


def main():
    for e in ["alice@example.com", "bob.smith+work@mail.co.uk", "no@tld", "@x.com", "a b@c.de"]:
        print(f"email {e!r:<28} {bool(EMAIL.match(e))}")
    for p in ["+598 2 1234 5678", "(02) 1234-5678", "099.123.4567", "12345", "+1-800-555-0199"]:
        m = PHONE.match(p)
        print(f"phone {p!r:<20}", m.groupdict() if m else None)
    for pw in ["Sh0rt!", "longpassword1!", "LongPassword1", "Long Pass w0rd!", "C0rrect-Horse"]:
        print(f"password {pw!r:<18} {'ok' if PASSWORD.match(pw) else 'weak'}")
    print("dates:", [m.groupdict() for m in DATE.finditer(TEXT)])
    for m in URL.finditer(TEXT):
        print("url:", m.group("host"), m.group("port"), m.group("path"), m.group("query"))
    amounts = [int(a.replace(",", "")) + (int(c) / 100 if c else 0) for a, c in MONEY.findall(TEXT)]
    print("money:", amounts, "total", sum(amounts))
    emails = re.findall(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+", TEXT)
    print("emails:", emails)
    redacted = SECRET.sub(lambda m: f"{m.group(1)}={m.group(2)}{'*' * len(m.group(3))}{m.group(2)}", TEXT)
    print(redacted.splitlines()[-1])
    words = re.split(r"[\s,;.]+", "split, these;words.and   more")
    print("split:", words, re.split(r"(-)", "a-b-c", maxsplit=1))
    print("subn:", re.subn(r"\d", "#", "a1b22c333"))
    print("case:", [camel_to_snake(n) for n in ("HTTPServerError", "getX", "simpleName", "already_snake")],
          [snake_to_camel(n) for n in ("make_it_work", "x_1_y")])
    print("fullmatch:", bool(re.fullmatch(r"[0-9a-f]+", "deadbeef")), bool(re.fullmatch(r"[0-9a-f]+", "deadbeefg")))
    print("ignorecase/multiline:", re.findall(r"^(\w+):", "Name: x\nage: 3\nEmail: y", re.M | re.I))
    print("non-greedy:", re.findall(r"<(.+?)>", "<a><b><c>"), re.findall(r"<(.+)>", "<a><b><c>"))
    print("backref:", re.findall(r"\b(\w+)\s+\1\b", "this is is a test test of the the end"))
    print("escape:", re.escape("1+1=2? (yes)"), bool(re.search(re.escape("a.b"), "aXb")))
    code = 'fn add(a, b) { return a + b; } // sum\nif (x >= 10 && y != "q\\"") { z = 3.5e2; } @'
    for tok in lex(code):
        print("  ", tok)
    m = re.match(r"(?P<key>\w+)=(?P<val>\w+)", "speed=fast")
    print("groups:", m.group(0), m.group("key", "val"), m.span("val"), m.lastindex, m.expand(r"\g<val>:\g<key>"))


if __name__ == "__main__":
    main()
