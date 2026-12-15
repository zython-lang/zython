import plistlib
from plistlib import dumps, loads, FMT_XML, FMT_BINARY, UID

d = {"name": "zy", "n": 42, "f": 1.5, "t": True, "l": [1, "two"], "d": {"k": b"\x00\x01"}}
x = dumps(d, fmt=FMT_XML, sort_keys=True)
print(x.decode().replace("\t", " ")[:120].splitlines()[3:6])
print(loads(x) == d, loads(dumps(d, fmt=FMT_BINARY)) == d)
print(dumps(UID(3), fmt=FMT_BINARY)[:8], loads(dumps([UID(7)], fmt=FMT_BINARY))[0].data)
print(loads(b"<?xml version='1.0'?><plist version='1.0'><dict><key>a</key><integer>1</integer></dict></plist>"))
try:
    loads(b"nope")
except plistlib.InvalidFileException:
    print("InvalidFileException")
