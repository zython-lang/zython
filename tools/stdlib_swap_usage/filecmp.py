import filecmp
import os
import tempfile
from filecmp import cmp, cmpfiles, dircmp

d = tempfile.mkdtemp()
def w(name, data):
    with open(os.path.join(d, name), "wb") as f:
        f.write(data)
w("a", b"same")
w("b", b"same")
w("c", b"diff!")
w("d", b"same")
pa, pb, pc = (os.path.join(d, n) for n in "abc")
print(cmp(pa, pb), cmp(pa, pc), cmp(pa, pb, shallow=False))
print(cmpfiles(d, d, ["a", "c"]))
os.mkdir(os.path.join(d, "L"))
os.mkdir(os.path.join(d, "R"))
for side, files in (("L", {"x": b"1", "y": b"2", "onlyl": b"3"}), ("R", {"x": b"1", "y": b"9", "onlyr": b"4"})):
    for n, data in files.items():
        with open(os.path.join(d, side, n), "wb") as f:
            f.write(data)
dc = dircmp(os.path.join(d, "L"), os.path.join(d, "R"))
print(dc.left_only, dc.right_only, dc.common, dc.same_files, dc.diff_files)
print(filecmp.DEFAULT_IGNORES[:2])
