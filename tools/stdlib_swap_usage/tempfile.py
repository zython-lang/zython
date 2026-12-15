import os
import tempfile

d = tempfile.mkdtemp(prefix="zy_")
print(os.path.isdir(d), os.path.basename(d).startswith("zy_"))
with tempfile.NamedTemporaryFile("w", dir=d, suffix=".x", delete=False) as f:
    f.write("abc")
    name = f.name
print(name.endswith(".x"), open(name).read())
with tempfile.TemporaryDirectory() as td:
    print(os.path.isdir(td))
print(os.path.exists(td), isinstance(tempfile.gettempdir(), str))
with tempfile.TemporaryFile() as t:
    t.write(b"xyz")
    t.seek(0)
    print(t.read())
os.unlink(name)
os.rmdir(d)
