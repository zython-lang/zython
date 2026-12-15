import codecs
import io
import os
import tempfile

print(codecs.lookup("utf-8").name, codecs.lookup("latin-1").name, codecs.lookup("UTF8").name, codecs.lookup("cp1252").name, codecs.lookup("utf-16").name)
text = "héllo €"
for enc in ("utf-8", "utf-16", "utf-16-le", "utf-32-be", "cp1252"):
    b = codecs.encode(text, enc)
    print(enc, b, codecs.decode(b, enc) == text)
print(codecs.encode("héllo", "latin-1"), codecs.decode(b"h\xe9llo", "latin-1"), codecs.decode(b"\x80", "cp1252"))
print("€".encode("latin-1", "replace"), "€".encode("ascii", "ignore"), "€".encode("ascii", "backslashreplace"), "€".encode("ascii", "xmlcharrefreplace"))
print(b"a\xffb".decode("utf-8", "replace"), b"a\xffb".decode("utf-8", "ignore"), b"a\xffb".decode("utf-8", "surrogateescape").encode("utf-8", "surrogateescape"))
try:
    b"\xff".decode("utf-8")
except UnicodeDecodeError as e:
    print("UnicodeDecodeError", e.start, e.reason)
try:
    "€".encode("ascii")
except UnicodeEncodeError as e:
    print("UnicodeEncodeError", e.start, e.encoding)
try:
    codecs.lookup("no-such-codec-zy")
except LookupError as e:
    print("LookupError")
print(codecs.BOM_UTF8, codecs.BOM_UTF16_LE, codecs.BOM_UTF32_BE, codecs.BOM == codecs.BOM_UTF16)
p = os.path.join(tempfile.mkdtemp(), "t.txt")
with codecs.open(p, "w", encoding="utf-16") as f:
    f.write(text + "\n")
with codecs.open(p, "r", encoding="utf-16") as f:
    print(repr(f.read()))
with open(p, "rb") as f:
    print(f.read()[:2] in (codecs.BOM_UTF16_LE, codecs.BOM_UTF16_BE))
with open(p, "w", encoding="latin-1", errors="replace") as f:
    f.write(text)
with open(p, "rb") as f:
    print(f.read())
with open(p, encoding="utf-8", errors="surrogateescape") as f:
    print(ascii(f.read()))
rd = codecs.getreader("utf-8")(io.BytesIO("aé\nb".encode("utf-8")))
print(rd.readline(), rd.read())
bio = io.BytesIO()
wr = codecs.getwriter("utf-16-be")(bio)
wr.write("hi")
print(bio.getvalue())
print(list(codecs.iterencode(["ab", "é"], "utf-8")), "".join(codecs.iterdecode([b"a\xc3", b"\xa9"], "utf-8")))
def handler(exc):
    return ("<%d>" % exc.start, exc.end)
codecs.register_error("zyhandler", handler)
print("a€b".encode("ascii", "zyhandler"), codecs.lookup_error("replace").__name__)
dec = codecs.getincrementaldecoder("utf-8")()
print(repr(dec.decode(b"\xc3")), repr(dec.decode(b"\xa9", True)))
enc = codecs.getincrementalencoder("utf-16")()
print(enc.encode("a"), enc.encode("b", True))
class Upper(codecs.IncrementalEncoder):
    def encode(self, input, final=False):
        return input.upper().encode("ascii")
e = Upper()
print(e.encode("abc"), e.errors, e.getstate(), e.reset())
class Dec(codecs.BufferedIncrementalDecoder):
    def _buffer_decode(self, input, errors, final):
        text = input.decode("ascii")
        return text, len(input)
d = Dec()
print(repr(d.decode(b"ab")), repr(d.decode(b"cd", True)), d.getstate())
class Dec2(codecs.IncrementalDecoder):
    def decode(self, input, final=False):
        return input.decode("latin-1")
d2 = Dec2("strict")
print(d2.decode(b"\xe9"), d2.errors, d2.getstate(), issubclass(Dec, codecs.IncrementalDecoder))
b = codecs.BufferedIncrementalEncoder()
print(b.errors, b.buffer)
