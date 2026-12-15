import mimetypes
import os
import tempfile

for u in ["a.html", "x.tar.gz", "foo.tgz", "http://x.com/a/b.png?q=1", "data:text/csv;base64,xx",
          "data:,hi", "noext", "a.JPG", ".bashrc", "f.rtf", "f.svgz", "/tmp/a.b/c", "music.mp3"]:
    print(u, mimetypes.guess_type(u), mimetypes.guess_type(u, strict=False))
print(mimetypes.guess_file_type("report.PDF"))
for t in ["text/plain", "image/jpeg", "application/rtf", "video/mp4", "text/x-nope", "TEXT/HTML"]:
    print(t, mimetypes.guess_extension(t), mimetypes.guess_extension(t, strict=False),
          mimetypes.guess_all_extensions(t)[:3])
mimetypes.add_type("application/x-zython", ".zy")
print(mimetypes.guess_type("prog.zy"), mimetypes.guess_extension("application/x-zython"))

d = tempfile.mkdtemp()
p = os.path.join(d, "my.types")
with open(p, "w") as f:
    f.write("# comment\napplication/x-thing  thg thx\n\ntext/x-other oth # trailing\n")
db = mimetypes.MimeTypes([p])
print(db.guess_type("a.thg"), db.guess_type("b.thx"), db.guess_type("c.oth"), db.guess_extension("application/x-thing"))
print(sorted(mimetypes.read_mime_types(p).items()))
print(mimetypes.read_mime_types(os.path.join(d, "missing")))
print(".tgz" in mimetypes.suffix_map, mimetypes.encodings_map[".gz"], len(mimetypes.types_map) > 100)
