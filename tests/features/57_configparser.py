import configparser
import io
import os
import tempfile

SRC = """
[DEFAULT]
base = /opt
Name = zed
[paths]
root = %(base)s/app
log = %(root)s/log
pct = 100%%
multi = line one
    line two

    line four
flag = Yes   ; trailing
# comment
; another
num = 42
pi = 3.5
[Other Sect]
k: v with spaces
"""

def err(e):
    print(type(e).__name__, "|", e)

p = configparser.ConfigParser(inline_comment_prefixes=(";",))
p.read_string(SRC)
print(p.sections(), list(p), len(p), "paths" in p, "nope" in p, p.has_section("DEFAULT"))
print(p.options("paths"), p.has_option("paths", "BASE"), p.has_option("paths", "zz"))
print(p.defaults(), p["paths"]["log"], p.get("paths", "root", raw=True))
print(p["paths"]["multi"].split("\n"), p["paths"]["flag"], p.getboolean("paths", "flag"))
print(p.getint("paths", "num"), p.getfloat("paths", "pi"), p.getint("paths", "zz", fallback=-1))
print(p.get("paths", "pct"), p.get("paths", "root", vars={"base": "/usr"}))
print(p.items("Other Sect"), p["Other Sect"]["K"])
print([(k, type(v).__name__) for k, v in p.items()])
sp = p["paths"]
print(len(sp), list(sp.keys())[:3], sp.get("zz"), sp.get("zz", "d"), sp.getint("num"), "num" in sp, sp.name)
print(list(sp.items())[:2], list(sp.values())[:1])
try:
    print(repr(p.get("nosec", "a")))
except Exception as ex:
    err(ex)
try:
    print(repr(p.get("paths", "zz")))
except Exception as ex:
    err(ex)
try:
    print(repr(p.set("paths", "bad", "50%")))
except Exception as ex:
    err(ex)
try:
    print(repr(p.add_section("paths")))
except Exception as ex:
    err(ex)
try:
    print(repr(p.add_section("DEFAULT")))
except Exception as ex:
    err(ex)
try:
    print(repr(p.getint("paths", "flag")))
except Exception as ex:
    err(ex)
try:
    print(repr(p.getboolean("paths", "multi")))
except Exception as ex:
    err(ex)
try:
    print(repr(p["paths"]["nope"]))
except Exception as ex:
    err(ex)
try:
    print(repr(p.remove_option("zz", "a")))
except Exception as ex:
    err(ex)
p.set("paths", "a", "%(zz)s")
p.set("paths", "b", "%(a)s")
p.set("paths", "c", "%(c)s")
def getv(sect, opt):
    try:
        print(repr(p.get(sect, opt)))
    except Exception as e:
        err(e)
getv("paths", "a")
getv("paths", "b")
getv("paths", "c")
p.add_section("new")
p["new"]["x"] = "1"
p["new"] = {"y": 2, "Z": "three"}
print(list(p["new"].items()), p.remove_option("new", "y"), p.remove_option("new", "y"), p.remove_section("new"), p.remove_section("new"))
out = io.StringIO()
p.write(out)
print(out.getvalue())
out = io.StringIO()
p.write(out, space_around_delimiters=False)
print(out.getvalue()[:40])

r = configparser.RawConfigParser(allow_no_value=True, delimiters=("=", "->"), comment_prefixes=("//",), strict=False)
r.read_string("[a]\nk -> v\nk2 = 5 # kept\nnovalue\n// gone\n[a]\nk = again\n")
print(r.items("a"), r.get("a", "novalue"), r.get("a", "k2"), r.has_option("a", "novalue"))
r.read_dict({"S": {"MixedCase": 1, "n": None}})
print(r.options("S"), r.get("S", "MixedCase"))
class Keep(configparser.ConfigParser):
    def optionxform(self, optionstr):
        return optionstr
k = Keep(defaults={"A": "1"}, interpolation=None)
k.read_string("[s]\nKey = %(A)s\n")
print(k.get("s", "Key"), k.defaults(), k.getint("s", "A"))
e = configparser.ConfigParser(interpolation=configparser.ExtendedInterpolation())
e.read_string("[a]\nx = 1\ny = ${x}2\n[b]\nz = ${a:y}-${a:x}$$\nw = ${a:nope}\nv = $oops\n")
print(e.get("b", "z"), e.get("a", "y"))
try:
    print(repr(e.get("b", "w")))
except Exception as ex:
    err(ex)
try:
    print(repr(e.get("b", "v")))
except Exception as ex:
    err(ex)
print(configparser.ConfigParser(interpolation=configparser.Interpolation()).BOOLEAN_STATES["on"])

def bad(text, strict=True, novalue=False, empty=True, default="DEFAULT"):
    try:
        cp = configparser.ConfigParser(strict=strict, allow_no_value=novalue,
                                       empty_lines_in_values=empty, default_section=default)
        cp.read_string(text)
        print("no error")
    except configparser.Error as ex:
        print(type(ex).__name__, "|", ex)
bad("a = 1\n")
bad("[s]\na = 1\n[s]\n")
bad("[s]\na = 1\nA = 2\n")
bad("[s]\njunk line\nmore junk\n")
bad("[s]\na\n  b\n", novalue=True)
bad("[s]\na = 1\n\n b = 2\n", empty=False)
bad("[s]\na = 1\nA = 2\n[s]\n", strict=False)
bad("[x]\nk = 1\n", default="x")
print(configparser.ConfigParser(default_section="x").default_section)

d = tempfile.mkdtemp()
fn = os.path.join(d, "t.ini")
with open(fn, "w") as fh:
    fh.write("[f]\nkey = valüe\n")
q = configparser.ConfigParser()
print(q.read([os.path.join(d, "missing.ini"), fn], encoding="utf-8") == [fn], q["f"]["key"])
q2 = configparser.ConfigParser()
with open(fn) as fh:
    q2.read_file(fh)
print(q2.sections(), q2.read(os.path.join(d, "none")))
os.remove(fn)
os.rmdir(d)
m = configparser.ConfigParser()
m.update({"u": {"a": "1"}, "v": {"b": "2"}})
m["u"].update({"c": "3"}, d="4")
print(list(m.keys()), [list(s.keys()) for s in m.values()])
print(m.pop("v").name)
print(m.pop("v", "gone"))
print(m["u"].setdefault("a", "9"), m["u"].pop("c"))
su = m["u"]
print(len(su), list(su))
print(list(su.items())[:5])
