# Hashes, compresión y fcntl: módulos reales de lib-dynload de CPython.
import _md5
import _sha2
import _blake2
import zlib
import _bz2
import fcntl

h = _md5.md5(b"hola")
h.update(b" mundo")
print(h.hexdigest())
print(_sha2.sha256(b"zython").hexdigest())
print(_blake2.blake2b(b"abc", digest_size=16).hexdigest())
c = zlib.compress(b"hola " * 20)
print(len(c), zlib.decompress(c)[:10], zlib.crc32(b"x"), zlib.adler32(b"abc"))
co = _bz2.BZ2Compressor()
d = co.compress(b"datos " * 50) + co.flush()
print(_bz2.BZ2Decompressor().decompress(d)[:12])
print(fcntl.fcntl(1, fcntl.F_GETFD) >= 0)
