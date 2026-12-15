import tomllib
import io
import datetime
from datetime import date, time, timedelta, timezone


def show(label, s, **kw):
    try:
        r = tomllib.loads(s, **kw)
        print(label, "->", r)
    except tomllib.TOMLDecodeError as e:
        print(label, "-> TOMLDecodeError:", e)
    except Exception as e:
        print(label, "->", type(e).__name__, e)


# --- basics
show("empty", "")
show("comment only", "# hi\n")
show("int", "a = 1")
show("neg int", "a = -17")
show("plus int", "a = +99")
show("underscore int", "a = 1_000_000")
show("zero", "a = 0")
show("hex", "a = 0xDEADBEEF\nb = 0xdead_beef")
show("oct", "a = 0o755")
show("bin", "a = 0b1101_0101")
show("float", "a = 3.14\nb = -0.01\nc = 5e22\nd = 1e-2\ne = 6.626e-34\nf = 224_617.445_991_228")
show("special floats", "a = inf\nb = -inf\nc = +inf\n")
show("nan", "a = nan\nb = +nan\nc = -nan")
r = tomllib.loads("a = nan")
print(r["a"] != r["a"])
show("bools", "a = true\nb = false")
show("basic string", 'a = "hello world"')
show("string escapes", 'a = "tab\\there\\nnl \\"q\\" back\\\\ \\u00e9 \\U0001F600 \\b\\f\\r"')
show("literal string", "a = 'C:\\Users\\x\\n'")
show("multiline basic", 'a = """\nRoses are red\nViolets are blue"""')
show("multiline trim", 'a = """\\\n   The quick brown \\\n   fox jumps"""')
show("multiline quotes", 'a = """say ""hi"" and """"x"""""')
show("multiline literal", "a = '''\nline1\n  line2\\n'''")
show("multiline literal quotes", "a = '''it''s'''' ''''")
show("unicode string", 'k = "héllo wörld ✓"')

# --- keys
show("bare key chars", "key-1_x = 1\n1234 = 2")
show("quoted keys", '"a b" = 1\n\'c.d\' = 2\n"" = 3')
show("dotted keys", "a.b.c = 1\na.b.d = 2\na.e = 3")
show("dotted spaces", "a . b = 1\n  c . \"d.e\" . f = 2")
show("table", "[a]\nb = 1\n[c]\nd = 2")
show("nested tables", "[a.b.c]\nx = 1\n[a.b]\ny = 2\n[a]\nz = 3")
show("super table later", "[x.y.z.w]\nq = 1\n[x]\nr = 2")
show("quoted table", '[ "a.b" . c ]\nv = 1')
show("table dotted overlap", "[fruit]\napple.color = \"red\"\napple.taste.sweet = true\n[fruit.apple.texture]\nsmooth = true")
show("array", "a = [1, 2, 3]\nb = []\nc = [ 'x', \"y\", ]")
show("nested array", "a = [[1, 2], [3, 4.5], ['x']]")
show("mixed array", 'a = [1, "two", 3.0, true, [4], {k = 5}]')
show("multiline array", "a = [\n  1, # one\n  2,\n  # c\n  3,\n]\n")
show("inline table", "a = {x = 1, y = 'z', w = {q = [1, 2]}}")
show("inline empty", "a = {}\nb = { }")
show("inline dotted", "a = {b.c = 1, b.d = 2}")
show("array of tables", "[[p]]\nn = 1\n[[p]]\nn = 2\n[[p]]\nn = 3")
show("aot sub", "[[a]]\nx = 1\n[a.b]\ny = 2\n[[a]]\nx = 3\n[[a.c]]\nz = 4")
show("aot nested", "[[fruits]]\nname = \"apple\"\n[fruits.physical]\ncolor = \"red\"\n[[fruits.varieties]]\nname = \"red delicious\"\n[[fruits.varieties]]\nname = \"granny smith\"\n[[fruits]]\nname = \"banana\"\n[[fruits.varieties]]\nname = \"plantain\"")
show("crlf", "a = 1\r\nb = \"x\"\r\n[t]\r\nc = [1,\r\n 2]\r\n")
show("comments", "a = 1 # one\n# two\n[t] # three\nb = 2 # four\n")
show("whitespace", "   a   =   1   \n\t[ t ]\t\n\tb=2\n")

# --- dates and times
show("date", "d = 1979-05-27")
show("local time", "t = 07:32:00\nu = 00:32:00.999999\nv = 23:59:59.1234567")
show("local datetime", "a = 1979-05-27T07:32:00\nb = 1979-05-27 07:32:00\nc = 1979-05-27t07:32:00.5")
show("offset datetime", "a = 1979-05-27T07:32:00Z\nb = 1979-05-27T00:32:00-07:00\nc = 1979-05-27T00:32:00.999999+05:30\nd = 1979-05-27 07:32:00z")
dt = tomllib.loads("a = 1979-05-27T07:32:00Z\nb = 1979-05-27T00:32:00-07:00\nc = 1979-05-27T07:32:00\nd = 1979-05-27\ne = 07:32:00")
print(type(dt["a"]).__name__, dt["a"].utcoffset(), type(dt["b"]).__name__, dt["b"].utcoffset(), dt["c"].tzinfo, type(dt["d"]).__name__, type(dt["e"]).__name__)
print(dt["a"] == datetime.datetime(1979, 5, 27, 7, 32, tzinfo=timezone.utc), dt["d"] == date(1979, 5, 27), dt["e"] == time(7, 32))
show("leap day", "a = 2024-02-29")
show("bad leap day", "a = 2023-02-29")
show("bad month", "a = 2023-13-01")
show("bad day", "a = 2023-04-31")
show("bad time hour", "a = 24:00:00")

# --- full document
doc = """
# This is a TOML document

title = "TOML Example"

[owner]
name = "Tom Preston-Werner"
dob = 1979-05-27T07:32:00-08:00

[database]
enabled = true
ports = [ 8000, 8001, 8002 ]
data = [ ["delta", "phi"], [3.14] ]
temp_targets = { cpu = 79.5, case = 72.0 }

[servers]

[servers.alpha]
ip = "10.0.0.1"
role = "frontend"

[servers.beta]
ip = "10.0.0.2"
role = "backend"
"""
d = tomllib.loads(doc)
print(sorted(d.keys()), d["title"], d["owner"]["dob"].isoformat(), d["database"]["ports"], d["servers"]["beta"]["role"])

# --- load from binary file
print(tomllib.load(io.BytesIO(b"a = 1\n[t]\nb = 'caf\xc3\xa9'\n")))
try:
    tomllib.load(io.StringIO("a = 1"))
except TypeError as e:
    print("TypeError:", e)
try:
    tomllib.loads(b"a = 1")
except TypeError as e:
    print("TypeError:", e)

# --- parse_float
class Money:
    def __init__(self, s):
        self.s = s

    def __repr__(self):
        return "Money(" + self.s + ")"


def money(s):
    return Money(s)


show("parse_float", "a = 1.5\nb = 2e3\nc = inf\nd = 7", parse_float=money)
show("parse_float neg", "a = [1.0, 2.5]", parse_float=lambda s: s + "!")
show("parse_float list", "a = 1.5", parse_float=lambda s: [s])

# --- errors
show("err invalid value", "a = ")
show("err invalid value 2", "a = xyz")
show("err invalid statement", "!!!")
show("err no equals", "a b")
show("err two on a line", "a = 1 b = 2")
show("err unclosed array", "a = [1, 2")
show("err unclosed array 2", "a = [1 2]")
show("err unclosed inline", "a = {x = 1")
show("err unterminated string", 'a = "abc')
show("err newline in string", 'a = "ab\nc"')
show("err newline literal", "a = 'ab\nc'")
show("err bad escape", 'a = "\\q"')
show("err bad hex", 'a = "\\u12G4"')
show("err surrogate", 'a = "\\ud800"')
show("err ctrl char", 'a = "x\x01y"')
show("err comment ctrl", "a = 1 # x\x07y")
show("err dup key", "a = 1\na = 2")
show("err dup table", "[a]\n[a]")
show("err table redefine", "[a]\nb = 1\n[a.b]\nc = 2")
show("err key then table", "a = 1\n[a]")
show("err dotted vs table", "[a]\nb.c = 1\n[a.b]\nd = 2")
show("err inline frozen", "a = {x = 1}\n[a.y]\nz = 1")
show("err inline mutate", "a = {x = 1}\na.y = 2")
show("err array frozen", "a = [1]\n[[a]]\nb = 1")
show("err aot over table", "[a]\n[[a]]")
show("err table over aot", "[[a]]\n[a]")
show("err dup inline key", "a = {x = 1, x = 2}")
show("err leading zero", "a = 012")
show("err double underscore", "a = 1__0")
show("err trailing underscore", "a = 1_")
show("err dot no digit", "a = 1.")
show("err bad key", "= 1")
show("err bad key part", "a. = 1")
show("err table missing bracket", "[a\nb = 1")
show("err aot missing bracket", "[[a]\nb = 1")
show("err multiline unterminated", 'a = """abc')
show("err ml literal unterminated", "a = '''abc")
show("err bad line continuation", 'a = """x\\ y\nz"""')
show("err end of doc", "a = [")
show("err key line 3", "a = 1\nb = 2\nc d")
show("err column", "key = value")

# --- exception object
try:
    tomllib.loads("a = 1\nb = =")
except tomllib.TOMLDecodeError as e:
    print(e.msg, e.pos, e.lineno, e.colno, repr(e.doc), isinstance(e, ValueError), str(e))
e2 = tomllib.TOMLDecodeError("custom", "abc\ndef", 5)
print(e2, e2.lineno, e2.colno)
e3 = tomllib.TOMLDecodeError("custom", "abc", 3)
print(str(e3))
