import configparser
import io
from configparser import ConfigParser, RawConfigParser, ExtendedInterpolation, NoSectionError, NoOptionError

text = """
[main]
name = zy
path = /opt/%(name)s
count = 3
ratio = 1.5
flag = yes

[extra]
k = v ; not a comment
# comment
"""
cp = ConfigParser()
cp.read_string(text)
print(cp.sections(), cp["main"]["path"], cp.getint("main", "count"), cp.getfloat("main", "ratio"), cp.getboolean("main", "flag"))
print(cp.get("main", "missing", fallback="dflt"), cp.has_option("main", "name"), dict(cp["extra"]))
cp.set("extra", "new", "1")
cp.add_section("third")
cp["third"] = {"a": "1", "b": "2"}
out = io.StringIO()
cp.write(out)
print(out.getvalue(), end="")
try:
    cp.get("nosuch", "x")
except NoSectionError as e:
    print("NoSectionError", e.section)
try:
    cp.get("main", "nosuch")
except NoOptionError as e:
    print("NoOptionError", e.option)
ei = ConfigParser(interpolation=ExtendedInterpolation())
ei.read_string("[a]\nx = 1\n[b]\ny = ${a:x}2\n")
print(ei["b"]["y"], RawConfigParser().sections())
