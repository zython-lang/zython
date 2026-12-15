import pathlib
import tempfile

p = pathlib.PurePosixPath("/usr/lib/python3/x.tar.gz")
print(p.name, p.stem, p.suffix, p.suffixes, p.parent, p.parts)
print(p.with_suffix(".zip"), p.with_name("y.txt"), p.relative_to("/usr"))
print(pathlib.PurePosixPath("a") / "b" / "c.txt", pathlib.PurePosixPath("/a/b").is_absolute())
d = pathlib.Path(tempfile.mkdtemp())
f = d / "t.txt"
f.write_text("hi\n")
print(f.read_text(), f.exists(), f.is_file(), d.is_dir(), [x.name for x in d.iterdir()])
f.unlink()
print(f.exists())
