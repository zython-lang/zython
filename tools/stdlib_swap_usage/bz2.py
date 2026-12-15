import bz2, _bz2
data = b"hello bzip2 " * 500 + bytes(range(256))
c = bz2.compress(data)
print(bz2.decompress(c) == data, c[:3], len(c) < len(data))
print(bz2.BZ2Compressor is _bz2.BZ2Compressor, bz2.BZ2Decompressor is _bz2.BZ2Decompressor)
comp = bz2.BZ2Compressor(5)
out = comp.compress(data[:1000]) + comp.compress(data[1000:]) + comp.flush()
print(bz2.decompress(out) == data)
try:
    comp.compress(b"x")
except ValueError as e:
    print("ValueError", e)
try:
    comp.flush()
except ValueError as e:
    print("ValueError", e)
dec = bz2.BZ2Decompressor()
print(dec.needs_input, dec.eof, dec.unused_data)
part = dec.decompress(out + b"TRAILING")
print(part == data, dec.eof, dec.unused_data, dec.needs_input)
try:
    dec.decompress(b"more")
except EOFError as e:
    print("EOFError", e)
try:
    bz2.BZ2Compressor(0)
except ValueError as e:
    print("ValueError", e)
try:
    bz2.decompress(b"not bzip2 data")
except OSError as e:
    print("OSError", e)
two = bz2.compress(b"one") + bz2.compress(b"two")
print(bz2.decompress(two))
dec2 = bz2.BZ2Decompressor()
chunk = dec2.decompress(out, 100)
print(len(chunk), dec2.eof, dec2.needs_input)
got = chunk
while not dec2.eof:
    got += dec2.decompress(b"", 1000)
print(got == data, dec2.unused_data, dec2.needs_input)
