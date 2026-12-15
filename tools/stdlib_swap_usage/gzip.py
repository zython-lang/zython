import gzip
import io
import os
import tempfile
from gzip import compress, decompress, GzipFile, BadGzipFile

data = b"hello hello hello " * 20
c = compress(data, 6, mtime=0)
print(c[:4], len(c) < len(data), decompress(c) == data, decompress(compress(b"")) == b"")
p = os.path.join(tempfile.mkdtemp(), "f.gz")
with gzip.open(p, "wb") as f:
    f.write(b"line1\nline2\n")
with gzip.open(p, "rb") as f:
    print(f.readline(), f.read())
with gzip.open(p, "rt") as f:
    print(f.read().split())
with GzipFile(fileobj=io.BytesIO(c)) as gf:
    print(gf.read(5), gf.name if False else "ok")
buf = io.BytesIO()
with GzipFile(fileobj=buf, mode="wb", mtime=0) as gf:
    gf.write(b"abc")
print(decompress(buf.getvalue()))
try:
    decompress(b"not gzip data")
except BadGzipFile as e:
    print("BadGzipFile")
