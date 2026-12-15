import io
import quopri
from quopri import encodestring, decodestring, encode, decode

print(encodestring(b"caf\xc3\xa9 = ok\n"))
print(decodestring(b"caf=C3=A9 =3D ok=\n"))
print(encodestring(b"a b \n", quotetabs=True), encodestring(b"x" * 80))
out = io.BytesIO()
encode(io.BytesIO(b"h\xe9llo\n"), out, quotetabs=False)
print(out.getvalue())
out2 = io.BytesIO()
decode(io.BytesIO(b"h=E9llo\n"), out2)
print(out2.getvalue())
print(decodestring(b"a_b", header=True))
