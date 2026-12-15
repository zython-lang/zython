import os
import tempfile

d = tempfile.mkdtemp()
p = os.path.join(d, "f.txt")
with open(p, "w") as f:
    f.write("abc")
print(os.path.getsize(p), os.path.basename(p), os.path.splitext(p)[1], os.path.isfile(p))
os.makedirs(os.path.join(d, "a", "b"))
print(sorted(os.listdir(d)), [t[1] for t in os.walk(d)][:2])
os.rename(p, p + "2")
print(os.path.exists(p), os.stat(p + "2").st_size, os.getcwd() == os.path.abspath("."))
os.environ["ZY_TEST_VAR"] = "1"
print(os.environ.get("ZY_TEST_VAR"), os.getenv("ZY_NOPE", "dflt"), os.sep, os.linesep == "\n", os.name)
print(os.path.join("a", "/b"), os.path.normpath("a/../b//c"), os.path.dirname("/x/y"), os.path.expanduser("~") != "~")
os.remove(p + "2")
os.rmdir(os.path.join(d, "a", "b"))
os.rmdir(os.path.join(d, "a"))
os.rmdir(d)
