"""base64: Base64, Base32, Base16 and Base85 encodings of bytes."""

_B64 = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
_B64URL = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
_B32 = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
_HEX = b"0123456789ABCDEF"
_B32HEX = b"0123456789ABCDEFGHIJKLMNOPQRSTUV"
_B85 = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz!#$%&()*+-;<=>?@^_`{|}~"
_Z85 = b"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-:+=^!/*?&<>()[]{}@%$#"
_A85 = b'!"#$%&\'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstu'
MAXLINESIZE = 76
MAXBINSIZE = 57


class Error(ValueError):
    pass


def _bytes(s):
    if isinstance(s, str):
        for ch in s:
            if ord(ch) > 127:
                raise ValueError("string argument should contain only ASCII characters")
        return s.encode("ascii")
    if isinstance(s, bytes):
        return s
    return bytes(s)


def _bin(s):
    if isinstance(s, str):
        raise TypeError("a bytes-like object is required, not 'str'")
    if isinstance(s, bytes):
        return s
    return bytes(s)


def _enc64(data, alphabet):
    out = []
    n = len(data)
    i = 0
    while i + 3 <= n:
        v = (data[i] << 16) | (data[i + 1] << 8) | data[i + 2]
        out.append(alphabet[(v >> 18) & 63])
        out.append(alphabet[(v >> 12) & 63])
        out.append(alphabet[(v >> 6) & 63])
        out.append(alphabet[v & 63])
        i += 3
    rest = n - i
    if rest == 1:
        v = data[i] << 16
        out.append(alphabet[(v >> 18) & 63])
        out.append(alphabet[(v >> 12) & 63])
        out.append(61)
        out.append(61)
    elif rest == 2:
        v = (data[i] << 16) | (data[i + 1] << 8)
        out.append(alphabet[(v >> 18) & 63])
        out.append(alphabet[(v >> 12) & 63])
        out.append(alphabet[(v >> 6) & 63])
        out.append(61)
    return bytes(out)


def _dec64(s, alphabet, validate):
    table = [-1] * 256
    for k in range(64):
        table[alphabet[k]] = k
    vals = []
    pad = 0
    for c in s:
        if c == 61:
            pad += 1
            continue
        t = table[c]
        if t < 0:
            if validate:
                raise Error("Only base64 data is allowed")
            continue
        if pad > 0:
            raise Error("Excess data after padding")
        vals.append(t)
    if len(vals) % 4 == 1:
        raise Error("Invalid base64-encoded string: number of data characters (" + str(len(vals)) + ") cannot be 1 more than a multiple of 4")
    if (len(vals) + pad) % 4 != 0 and pad > 0 or (pad == 0 and len(vals) % 4 != 0):
        if (len(vals) + pad) % 4 != 0:
            raise Error("Incorrect padding")
    out = []
    i = 0
    n = len(vals)
    while i + 4 <= n:
        v = (vals[i] << 18) | (vals[i + 1] << 12) | (vals[i + 2] << 6) | vals[i + 3]
        out.append((v >> 16) & 255)
        out.append((v >> 8) & 255)
        out.append(v & 255)
        i += 4
    rest = n - i
    if rest == 2:
        v = (vals[i] << 18) | (vals[i + 1] << 12)
        out.append((v >> 16) & 255)
    elif rest == 3:
        v = (vals[i] << 18) | (vals[i + 1] << 12) | (vals[i + 2] << 6)
        out.append((v >> 16) & 255)
        out.append((v >> 8) & 255)
    return bytes(out)


def b64encode(s, altchars=None):
    """Base64 of the bytes `s`."""
    data = _bin(s)
    if altchars is None:
        return _enc64(data, _B64)
    alt = _bytes(altchars)
    return _enc64(data, _B64[:62] + alt[:2])


def b64decode(s, altchars=None, validate=False):
    """The bytes encoded in the Base64 `s` (bytes or ASCII str)."""
    data = _bytes(s)
    if altchars is None:
        return _dec64(data, _B64, validate)
    alt = _bytes(altchars)
    return _dec64(data, _B64[:62] + alt[:2], validate)


def standard_b64encode(s):
    return b64encode(s)


def standard_b64decode(s):
    return b64decode(s)


def urlsafe_b64encode(s):
    return _enc64(_bin(s), _B64URL)


def urlsafe_b64decode(s):
    return _dec64(_bytes(s), _B64URL, False)


def encodebytes(s):
    """Base64 in lines of 76 characters, each ending in a newline."""
    enc = b64encode(s)
    out = b""
    i = 0
    while i < len(enc):
        out = out + enc[i:i + 76] + b"\n"
        i += 76
    return out


def decodebytes(s):
    return b64decode(s)


def _b32enc(alphabet, s):
    data = _bin(s)
    out = []
    i = 0
    n = len(data)
    while i < n:
        chunk = data[i:i + 5]
        k = len(chunk)
        v = 0
        for b in chunk:
            v = (v << 8) | b
        v = v << (8 * (5 - k))
        nchars = [0, 2, 4, 5, 7, 8][k]
        for j in range(8):
            if j < nchars:
                out.append(alphabet[(v >> (35 - 5 * j)) & 31])
            else:
                out.append(61)
        i += 5
    return bytes(out)


def _b32dec(alphabet, s, casefold, map01):
    data = _bytes(s)
    if len(data) % 8 != 0:
        raise Error("Incorrect padding")
    if map01 is not None:
        m = _bytes(map01)
        if len(m) != 1:
            raise AssertionError(repr(m))
        mapped = []
        for c in data:
            if c == 48:
                mapped.append(79)
            elif c == 49:
                mapped.append(m[0])
            else:
                mapped.append(c)
        data = bytes(mapped)
    if casefold:
        data = data.upper()
    end = len(data)
    while end > 0 and data[end - 1] == 61:
        end -= 1
    padchars = len(data) - end
    table = [-1] * 256
    for k in range(32):
        table[alphabet[k]] = k
    out = []
    acc = 0
    i = 0
    while i < end:
        acc = 0
        for k in range(i, min(i + 8, end)):
            t = table[data[k]]
            if t < 0:
                raise Error("Non-base32 digit found")
            acc = (acc << 5) + t
        for j in range(5):
            out.append((acc >> (32 - 8 * j)) & 255)
        i += 8
    if padchars not in (0, 1, 3, 4, 6):
        raise Error("Incorrect padding")
    if padchars > 0 and len(out) > 0:
        acc = acc << (5 * padchars)
        keep = (43 - 5 * padchars) // 8
        del out[len(out) - 5:]
        for j in range(keep):
            out.append((acc >> (32 - 8 * j)) & 255)
    return bytes(out)


def b32encode(s):
    """Base32 of the bytes `s`."""
    return _b32enc(_B32, s)


def b32decode(s, casefold=False, map01=None):
    """The bytes encoded in the Base32 `s` (bytes or ASCII str)."""
    return _b32dec(_B32, s, casefold, map01)


def b32hexencode(s):
    """Base32 of the bytes `s` with the extended hex alphabet (RFC 4648)."""
    return _b32enc(_B32HEX, s)


def b32hexdecode(s, casefold=False):
    """The bytes encoded in the extended-hex Base32 `s`."""
    return _b32dec(_B32HEX, s, casefold, None)


def b16encode(s):
    """The bytes `s` in uppercase hexadecimal."""
    out = []
    for b in _bin(s):
        out.append(_HEX[b >> 4])
        out.append(_HEX[b & 15])
    return bytes(out)


def b16decode(s, casefold=False):
    data = _bytes(s)
    if casefold:
        data = data.upper()
    if len(data) % 2 != 0:
        raise Error("Odd-length string")
    out = []
    for i in range(0, len(data), 2):
        hi = _HEX.find(bytes([data[i]]))
        lo = _HEX.find(bytes([data[i + 1]]))
        if hi < 0 or lo < 0:
            raise Error("Non-base16 digit found")
        out.append(hi * 16 + lo)
    return bytes(out)


def _enc85(data, alphabet, pad, foldnuls, foldspaces):
    """Base85 words of `data` (big endian, zero padded to 4 bytes) as bytes."""
    padding = (-len(data)) % 4
    if padding:
        data = data + b"\0" * padding
    out = []
    i = 0
    n = len(data)
    last = 0
    while i < n:
        word = (data[i] << 24) | (data[i + 1] << 16) | (data[i + 2] << 8) | data[i + 3]
        last = len(out)
        if foldnuls and word == 0:
            out.append(122)
        elif foldspaces and word == 0x20202020:
            out.append(121)
        else:
            d4 = word % 85
            word //= 85
            d3 = word % 85
            word //= 85
            d2 = word % 85
            word //= 85
            d1 = word % 85
            d0 = word // 85
            out.append(alphabet[d0])
            out.append(alphabet[d1])
            out.append(alphabet[d2])
            out.append(alphabet[d3])
            out.append(alphabet[d4])
        i += 4
    if padding and not pad:
        if len(out) - last == 1 and out[last] == 122:
            del out[last:]
            for _ in range(5):
                out.append(alphabet[0])
        del out[len(out) - padding:]
    return bytes(out)


def a85encode(b, *, foldspaces=False, wrapcol=0, pad=False, adobe=False):
    """Ascii85 of the bytes `b`.

    `foldspaces` writes four spaces as `y`, `wrapcol` breaks the output
    into lines of that many characters, `pad` keeps the zero padding of the
    last group and `adobe` frames the result in `<~` and `~>`.
    """
    result = _enc85(_bin(b), _A85, pad, True, foldspaces)
    if adobe:
        result = b"<~" + result
    if wrapcol:
        width = wrapcol
        if adobe and width < 2:
            width = 2
        elif width < 1:
            width = 1
        lines = []
        for i in range(0, len(result), width):
            lines.append(result[i:i + width])
        if adobe and len(lines[-1]) + 2 > width:
            lines.append(b"")
        result = b"\n".join(lines)
    if adobe:
        result = result + b"~>"
    return result


def a85decode(b, *, foldspaces=False, adobe=False, ignorechars=b" \t\n\r\v"):
    """The bytes encoded in the Ascii85 `b` (bytes or ASCII str)."""
    data = _bytes(b)
    ignore = _bytes(ignorechars)
    if adobe:
        if not data.endswith(b"~>"):
            raise ValueError("Ascii85 encoded byte sequences must end with b'~>'")
        if data.startswith(b"<~"):
            data = data[2:-2]
        else:
            data = data[:-2]
    out = []
    group = []
    for x in data + b"uuuu":
        if 33 <= x <= 117:
            group.append(x)
            if len(group) == 5:
                acc = 0
                for d in group:
                    acc = 85 * acc + (d - 33)
                if acc > 0xFFFFFFFF:
                    raise ValueError("Ascii85 overflow")
                out.append((acc >> 24) & 255)
                out.append((acc >> 16) & 255)
                out.append((acc >> 8) & 255)
                out.append(acc & 255)
                group = []
        elif x == 122:
            if len(group) > 0:
                raise ValueError("z inside Ascii85 5-tuple")
            for _ in range(4):
                out.append(0)
        elif foldspaces and x == 121:
            if len(group) > 0:
                raise ValueError("y inside Ascii85 5-tuple")
            for _ in range(4):
                out.append(32)
        elif x in ignore:
            continue
        else:
            raise ValueError("Non-Ascii85 digit found: " + chr(x))
    padding = 4 - len(group)
    if padding:
        del out[len(out) - padding:]
    return bytes(out)


def _dec85(data, alphabet, name):
    table = [-1] * 256
    for k in range(85):
        table[alphabet[k]] = k
    padding = (-len(data)) % 5
    out = []
    i = 0
    n = len(data)
    while i < n:
        acc = 0
        for j in range(5):
            if i + j < n:
                t = table[data[i + j]]
                if t < 0:
                    raise ValueError("bad " + name + " character at position " + str(i + j))
            else:
                t = 84
            acc = acc * 85 + t
        if acc > 0xFFFFFFFF:
            raise ValueError(name + " overflow in hunk starting at byte " + str(i))
        out.append((acc >> 24) & 255)
        out.append((acc >> 16) & 255)
        out.append((acc >> 8) & 255)
        out.append(acc & 255)
        i += 5
    if padding:
        del out[len(out) - padding:]
    return bytes(out)


def b85encode(b, pad=False):
    """Base85 (the alphabet of git binary patches) of the bytes `b`."""
    return _enc85(_bin(b), _B85, pad, False, False)


def b85decode(b):
    """The bytes encoded in the Base85 `b` (bytes or ASCII str)."""
    return _dec85(_bytes(b), _B85, "base85")


def z85encode(s):
    """Z85 (ZeroMQ) encoding of the bytes `s`."""
    return _enc85(_bin(s), _Z85, False, False, False)


def z85decode(s):
    """The bytes encoded in the Z85 `s` (bytes or ASCII str)."""
    return _dec85(_bytes(s), _Z85, "z85")


def encode(input, output):
    """Base64-encode the binary file `input` into the binary file `output`."""
    while True:
        s = input.read(MAXBINSIZE)
        if not s:
            break
        while len(s) < MAXBINSIZE:
            more = input.read(MAXBINSIZE - len(s))
            if not more:
                break
            s = s + more
        output.write(b64encode(s) + b"\n")


def decode(input, output):
    """Base64-decode the binary file `input` into the binary file `output`."""
    while True:
        line = input.readline()
        if not line:
            break
        output.write(b64decode(line))
