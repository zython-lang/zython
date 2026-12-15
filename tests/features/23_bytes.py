# bytes, bytearray, memoryview
b = b"hello \xff\x00"
print(b, len(b), b[0], b[1:3], list(b[:3]))
print(b.hex(), bytes.fromhex("48 49"), b"abc".upper(), b"a,b".split(b","))
print(bytes(3), bytes([65, 66]), bytes("é", "utf-8"), "é".encode("latin-1"))
print(b"\xc3\xa9".decode(), b"\xff".decode("latin-1"), b"ab" + b"cd", b"ab" * 2)
print(b"x" in b"xyz", b"abc".startswith(b"ab"), b"abc".find(b"c"), b"  a ".strip())
ba = bytearray(b"abc")
ba[0] = 65
ba.append(100)
ba.extend(b"ef")
ba += b"!"
print(ba, len(ba), ba.pop(), bytes(ba))
del ba[1:3]
print(ba, ba.replace(b"A", b"z"))
mv = memoryview(bytearray(b"abcdef"))
print(len(mv), mv[0], bytes(mv[1:4]), mv.tolist()[:3])
mv[0] = 90
print(bytes(mv), mv.nbytes, mv.readonly, memoryview(b"xy").readonly)
sub = mv[2:4]
sub[0] = 33
print(bytes(mv))
print(repr(b"'\""), b"%d-%s" % (5, b"z"), int.from_bytes(b"\x01\x02", "big"))
