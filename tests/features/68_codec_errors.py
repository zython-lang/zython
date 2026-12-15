# str.encode/bytes.decode error handlers: surrogateescape, replace, ignore,
# backslashreplace, xmlcharrefreplace; UnicodeEncodeError caught.
b = "café".encode("utf-8")
s = b.decode("ascii", "surrogateescape")
print(len(s), [hex(ord(c)) for c in s])
print(s.encode("ascii", "surrogateescape"))
s = b"caf\xc3\xa9 \xff".decode("ascii", "surrogateescape")
print(len(s), [ord(c) for c in s], s.encode("ascii", "surrogateescape"), s.encode("utf-8", "surrogateescape"))
def has_sur(x):
    try:
        x.encode()
        return False
    except UnicodeEncodeError:
        return True
print(has_sur(s), has_sur("café"))
try:
    "café".encode("ascii")
except UnicodeEncodeError as e:
    print("UEE", e)
print("café".encode("ascii", "replace"), "café".encode("ascii", "ignore"), "café".encode("ascii", "backslashreplace"), "café€".encode("latin-1", "xmlcharrefreplace"))
print(b"a\xffb".decode("utf-8", "backslashreplace"), b"a\xffb".decode("utf-8", "surrogateescape").encode("utf-8", "surrogateescape"))
