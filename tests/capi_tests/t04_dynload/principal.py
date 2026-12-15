# Módulos de extensión reales de CPython (lib-dynload), sin recompilar: el
# mismo .so que usa CPython, cargado por la C-API de Zython.
import _bisect
import _heapq
import _statistics
import _random
import binascii
import _struct

xs = [1, 3, 5, 7, 9]
_bisect.insort_right(xs, 4)
print(xs, _bisect.bisect_left(xs, 7), _bisect.bisect_right(xs, 100))

h = [9, 2, 7, 1, 8]
_heapq.heapify(h)
print(h[0], _heapq.heappop(h), _heapq.heappushpop(h, 0))

print(round(_statistics._normal_dist_inv_cdf(0.975, 10.0, 2.0), 6))

r = _random.Random(2026)
print(r.getrandbits(32), r.getrandbits(3))
print(round(r.random(), 12))
r.seed(7)
print(r.getrandbits(64))
r.seed(2**100 + 3)
print(r.getrandbits(20))

print(binascii.hexlify(b"zython"), binascii.unhexlify(b"7a79"))
print(binascii.crc32(b"hola mundo"), binascii.b2a_base64(b"abc"))

s = _struct.Struct("<ihd")
print(s.size, s.pack(-5, 300, 2.5))
print(s.unpack(s.pack(-5, 300, 2.5)))
print(_struct.pack(">f", 1.5), _struct.unpack(">e", b"\x3c\x00"))
try:
    _struct.pack("<h", 70000)
except Exception as e:
    print("error:", e)
