import os
import shutil
import tempfile

d = tempfile.mkdtemp()
src = os.path.join(d, "a.txt")
with open(src, "w") as f:
    f.write("data\n")
shutil.copy(src, os.path.join(d, "b.txt"))
shutil.copytree(d, os.path.join(d, "sub"), ignore=shutil.ignore_patterns("sub"))
print(sorted(os.listdir(d)), sorted(os.listdir(os.path.join(d, "sub"))))
shutil.move(os.path.join(d, "b.txt"), os.path.join(d, "c.txt"))
print(sorted(os.listdir(d)), shutil.which("sh") is not None)
shutil.rmtree(d)
print(os.path.exists(d), shutil.disk_usage("/").total > 0)
