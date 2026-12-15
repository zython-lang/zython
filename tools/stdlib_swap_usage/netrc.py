import netrc
import os
import tempfile
from netrc import netrc as Netrc, NetrcParseError

p = os.path.join(tempfile.mkdtemp(), ".netrc")
with open(p, "w") as f:
    f.write("machine example.org login bob password s3cret\nmachine other login al account acc password pw\ndefault login anon password a@b\nmacdef init\n  cd /x\n\n")
os.chmod(p, 0o600)
n = Netrc(p)
print(n.authenticators("example.org"), n.authenticators("other"), n.authenticators("zzz"))
print(sorted(n.hosts), list(n.macros), n.macros["init"])
print(repr(n)[:30])
bad = os.path.join(os.path.dirname(p), "bad")
with open(bad, "w") as f:
    f.write("machine only")
os.chmod(bad, 0o600)
try:
    Netrc(bad)
except NetrcParseError as e:
    print("NetrcParseError", e.msg[:20], e.lineno)
