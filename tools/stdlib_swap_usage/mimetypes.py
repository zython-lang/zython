import mimetypes
from mimetypes import guess_type, guess_extension, guess_all_extensions, MimeTypes, add_type

print(guess_type("a.txt"), guess_type("x.tar.gz"), guess_type("p.PNG"), guess_type("noext"))
print(guess_type("http://h/p.html"), guess_type("a.json"), guess_type("s.css"), guess_type("a.unknownzy"))
print(guess_extension("text/html"), guess_extension("image/jpeg") in (".jpg", ".jpe", ".jpeg"), guess_extension("no/type"))
add_type("application/x-zy", ".zy")
print(guess_type("f.zy"), ".zy" in guess_all_extensions("application/x-zy"))
m = MimeTypes()
print(m.guess_type("a.pdf"), m.guess_type("a.zip", strict=False)[0])
print(mimetypes.types_map[".js"] in ("text/javascript", "application/javascript"), mimetypes.inited)
