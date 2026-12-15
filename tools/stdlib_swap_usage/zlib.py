import zlib

data = b"hello hello hello hello " * 10
c = zlib.compress(data)
print(len(c) < len(data), zlib.decompress(c) == data)
print(zlib.crc32(b"abc"), zlib.adler32(b"abc"))
co = zlib.compressobj(9)
x = co.compress(data) + co.flush()
print(zlib.decompressobj().decompress(x) == data, zlib.decompress(zlib.compress(b"", 1)))
try:
    zlib.decompress(b"junk")
except zlib.error:
    print("zlib.error")
