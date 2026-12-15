"""A binary archive format built with struct: a header, an index of entries
with offsets, little- and big-endian fields, CRC32 checksums, variable
length integers, in-place patching through memoryview, corruption
detection, base64 transport and a hex dump.
"""
import base64
import binascii
import io
import struct
import zlib

MAGIC = b"ZYAR"
VERSION = 2
HEADER = struct.Struct("<4sHHI")         # magic, version, flags, entry count
ENTRY = struct.Struct("<HIIIB")          # name length, offset, size, crc32, kind
FOOTER = struct.Struct(">Q")             # total length, big-endian
KIND_TEXT, KIND_BINARY, KIND_COMPRESSED = 1, 2, 3


class ArchiveError(Exception):
    pass


def write_varint(n):
    out = bytearray()
    while True:
        byte = n & 0x7F
        n >>= 7
        if n:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def read_varint(data, pos):
    shift = result = 0
    while True:
        b = data[pos]
        pos += 1
        result |= (b & 0x7F) << shift
        if not b & 0x80:
            return result, pos
        shift += 7


def pack(files, compress_over=64):
    body = io.BytesIO()
    index = []
    for name, content in files:
        raw = content.encode() if isinstance(content, str) else bytes(content)
        kind = KIND_TEXT if isinstance(content, str) else KIND_BINARY
        stored = raw
        if len(raw) > compress_over:
            packed = zlib.compress(raw)
            if len(packed) < len(raw):
                stored, kind = packed, KIND_COMPRESSED
        offset = body.tell()
        body.write(write_varint(len(raw)))
        body.write(stored)
        index.append((name.encode(), offset, body.tell() - offset, zlib.crc32(raw), kind))
    out = bytearray(HEADER.pack(MAGIC, VERSION, 0, len(index)))
    for name, offset, size, crc, kind in index:
        out += ENTRY.pack(len(name), offset, size, crc, kind) + name
    data_start = len(out)
    out += body.getvalue()
    out += FOOTER.pack(len(out) + FOOTER.size)
    return bytes(out), data_start


def unpack(blob):
    if len(blob) < HEADER.size + FOOTER.size:
        raise ArchiveError("too short")
    magic, version, flags, count = HEADER.unpack_from(blob, 0)
    if magic != MAGIC:
        raise ArchiveError(f"bad magic {magic!r}")
    if version != VERSION:
        raise ArchiveError(f"unsupported version {version}")
    (total,) = FOOTER.unpack_from(blob, len(blob) - FOOTER.size)
    if total != len(blob):
        raise ArchiveError(f"length mismatch: footer says {total}, have {len(blob)}")
    pos = HEADER.size
    entries = []
    for _ in range(count):
        name_len, offset, size, crc, kind = ENTRY.unpack_from(blob, pos)
        pos += ENTRY.size
        name = blob[pos:pos + name_len].decode()
        pos += name_len
        entries.append((name, offset, size, crc, kind))
    data_start = pos
    files = {}
    for name, offset, size, crc, kind in entries:
        chunk = blob[data_start + offset:data_start + offset + size]
        length, p = read_varint(chunk, 0)
        stored = chunk[p:]
        raw = zlib.decompress(stored) if kind == KIND_COMPRESSED else stored
        if len(raw) != length:
            raise ArchiveError(f"{name}: length {len(raw)} != {length}")
        if zlib.crc32(raw) != crc:
            raise ArchiveError(f"{name}: checksum mismatch")
        files[name] = raw.decode() if kind == KIND_TEXT or (kind == KIND_COMPRESSED and is_text(raw)) else raw
    return files, entries


def is_text(raw):
    try:
        raw.decode()
        return all(32 <= b < 127 or b in (9, 10) for b in raw)
    except UnicodeDecodeError:
        return False


def hexdump(data, width=16):
    lines = []
    for off in range(0, len(data), width):
        chunk = data[off:off + width]
        hexes = " ".join(f"{b:02x}" for b in chunk)
        text = "".join(chr(b) if 32 <= b < 127 else "." for b in chunk)
        lines.append(f"{off:08x}  {hexes:<{width * 3}} |{text}|")
    return "\n".join(lines)


def main():
    files = [
        ("readme.txt", "Zython archive demo\n" * 3),
        ("numbers.bin", struct.pack("<10i", *range(-5, 5))),
        ("big.txt", "the quick brown fox " * 40),
        ("empty", b""),
        ("unicode.txt", "ñandú, 漢字, emoji 🎉"),
    ]
    # Uncompressed: every size below is the format's, not deflate's.
    blob, data_start = pack(files, compress_over=10 ** 9)
    print("archive bytes:", len(blob), "data starts at", data_start)
    packed, _ = pack(files)
    print("compressed archive: smaller", len(packed) < len(blob), "same files", unpack(packed)[0] == unpack(blob)[0],
          "kinds", [e[4] for e in unpack(packed)[1]])
    print(hexdump(blob[:64]))
    out, entries = unpack(blob)
    for name, offset, size, crc, kind in entries:
        print(f"  {name:<12} off={offset:<5} size={size:<5} crc={crc:08x} kind={kind}")
    print("round trip:", all(out[n] == (c if isinstance(c, str) else bytes(c)) for n, c in files))
    print("numbers:", struct.unpack("<10i", out["numbers.bin"]))
    print("varints:", [write_varint(n).hex() for n in (0, 1, 127, 128, 300, 2 ** 32)],
          [read_varint(write_varint(n), 0)[0] for n in (300, 2 ** 40 + 7)])
    corrupt = bytearray(blob)
    view = memoryview(corrupt)
    view[data_start + 3] ^= 0xFF
    for name, mutate in [
        ("flipped byte", bytes(corrupt)),
        ("bad magic", b"NOPE" + blob[4:]),
        ("truncated", blob[:-5]),
        ("future version", blob[:4] + struct.pack("<H", 9) + blob[6:]),
        ("tiny", b"ZY"),
    ]:
        try:
            unpack(mutate)
            print(f"{name}: accepted?!")
        except (ArchiveError, zlib.error) as e:
            print(f"{name}: {type(e).__name__}: {e}")
    view.release()
    b64 = base64.b64encode(blob)
    print("base64:", len(b64), b64[:24].decode(), "...", base64.b64decode(b64) == blob)
    print("hexlify:", binascii.hexlify(blob[:8], "-").decode(), binascii.crc32(blob) == zlib.crc32(blob))
    fields = struct.unpack(">HbBf?3s", struct.pack(">HbBf?3s", 65535, -1, 200, 1.5, True, b"abc"))
    print("struct fields:", fields, struct.calcsize("<HIIIB"), struct.calcsize("@HIIIB") >= 15)
    ba = bytearray(b"hello world")
    ba[0:5] = b"HELLO"
    ba.extend(b"!")
    del ba[5]
    print("bytearray:", ba, ba.find(b"o"), ba.count(b"l"), bytes(reversed(ba)), ba.upper().decode())
    mv = memoryview(bytes(range(10)))
    print("memoryview:", mv[2:6].tolist(), mv[::3].tobytes(), mv.nbytes, mv[-1])
    print("int bytes:", (1024).to_bytes(4, "big"), int.from_bytes(b"\x00\x10", "little"), (-2).to_bytes(2, "big", signed=True))


if __name__ == "__main__":
    main()
