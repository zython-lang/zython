import linecache
import os
import tempfile
from linecache import getline, getlines, clearcache, checkcache, lazycache

p = os.path.join(tempfile.mkdtemp(), "t.py")
with open(p, "w") as f:
    f.write("first\nsecond\nthird\n")
print(repr(getline(p, 2)), repr(getline(p, 9)), repr(getline(p, 0)), getlines(p))
with open(p, "a") as f:
    f.write("fourth\n")
checkcache(p)
print(len(getlines(p)))
clearcache()
print(repr(getline("/no/such/file.py", 1)), lazycache("<stdin>", {}))
print(linecache.cache == {} or isinstance(linecache.cache, dict))
