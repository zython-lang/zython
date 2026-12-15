"""binascii: conversions between binary data and ASCII encodings.

Hexadecimal (`hexlify`, `unhexlify`), base64 (`b2a_base64`, `a2b_base64`),
uuencode (`b2a_uu`, `a2b_uu`), quoted-printable (`b2a_qp`, `a2b_qp`) and
the checksums `crc32` and `crc_hqx`. Results and error messages are the same
as CPython's.
"""

__all__ = ["Error", "Incomplete", "hexlify", "unhexlify", "b2a_hex", "a2b_hex",
           "b2a_base64", "a2b_base64", "b2a_uu", "a2b_uu", "b2a_qp", "a2b_qp",
           "crc32", "crc_hqx"]


class Error(ValueError):
    pass


class Incomplete(Exception):
    pass


def _ascii_bytes(data):
    # The a2b_* functions take bytes or an ASCII-only str.
    if isinstance(data, str):
        for ch in data:
            if ord(ch) > 127:
                raise ValueError("string argument should contain only ASCII characters")
        return data.encode("ascii")
    return bytes(data)


_HEX = b"0123456789abcdef"


def hexlify(data, sep=None, bytes_per_sep=1):
    """Hexadecimal representation of binary data."""
    data = bytes(data)
    out = bytearray()
    for b in data:
        out.append(_HEX[b >> 4])
        out.append(_HEX[b & 15])
    if sep is None or len(data) == 0:
        return bytes(out)
    sepb = _ascii_bytes(sep)
    if len(sepb) != 1:
        raise ValueError("sep must be length 1.")
    n = bytes_per_sep
    if n == 0:
        return bytes(out)
    step = abs(n)
    pairs = [bytes(out[i:i + 2]) for i in range(0, len(out), 2)]
    groups = []
    if n > 0:
        # Groups are counted from the right.
        first = len(pairs) % step
        if first:
            groups.append(b"".join(pairs[:first]))
        for i in range(first, len(pairs), step):
            groups.append(b"".join(pairs[i:i + step]))
    else:
        for i in range(0, len(pairs), step):
            groups.append(b"".join(pairs[i:i + step]))
    return sepb.join(groups)


def b2a_hex(data, sep=None, bytes_per_sep=1):
    """Hexadecimal representation of binary data."""
    return hexlify(data, sep, bytes_per_sep)


def _hexval(c):
    if 48 <= c <= 57:
        return c - 48
    if 97 <= c <= 102:
        return c - 87
    if 65 <= c <= 70:
        return c - 55
    return -1


def unhexlify(hexstr):
    """Binary data of hexadecimal representation."""
    s = _ascii_bytes(hexstr)
    if len(s) % 2 != 0:
        raise Error("Odd-length string")
    out = bytearray()
    for i in range(0, len(s), 2):
        hi = _hexval(s[i])
        lo = _hexval(s[i + 1])
        if hi < 0 or lo < 0:
            raise Error("Non-hexadecimal digit found")
        out.append(hi * 16 + lo)
    return bytes(out)


def a2b_hex(hexstr):
    """Binary data of hexadecimal representation."""
    return unhexlify(hexstr)


_B64 = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
_B64_REV = [-1] * 256
for _i in range(64):
    _B64_REV[_B64[_i]] = _i


def b2a_base64(data, *, newline=True):
    """Base64-code line of data."""
    data = bytes(data)
    out = bytearray()
    n = len(data)
    i = 0
    while i + 3 <= n:
        v = (data[i] << 16) | (data[i + 1] << 8) | data[i + 2]
        out.append(_B64[(v >> 18) & 63])
        out.append(_B64[(v >> 12) & 63])
        out.append(_B64[(v >> 6) & 63])
        out.append(_B64[v & 63])
        i += 3
    rest = n - i
    if rest == 1:
        v = data[i] << 16
        out.append(_B64[(v >> 18) & 63])
        out.append(_B64[(v >> 12) & 63])
        out.append(61)
        out.append(61)
    elif rest == 2:
        v = (data[i] << 16) | (data[i + 1] << 8)
        out.append(_B64[(v >> 18) & 63])
        out.append(_B64[(v >> 12) & 63])
        out.append(_B64[(v >> 6) & 63])
        out.append(61)
    if newline:
        out.append(10)
    return bytes(out)


def a2b_base64(data, *, strict_mode=False):
    """Decode a line of base64 data."""
    s = _ascii_bytes(data)
    out = bytearray()
    quad_pos = 0
    leftchar = 0
    pads = 0
    padding_started = False
    i = 0
    n = len(s)
    while i < n:
        c = s[i]
        i += 1
        if c == 61:
            if strict_mode:
                if i == 1:
                    raise Error("Leading padding not allowed")
                if quad_pos == 0 or quad_pos + pads >= 4:
                    raise Error("Excess padding not allowed")
                if quad_pos == 1:
                    raise Error("Invalid base64-encoded string: number of data "
                                "characters (%d) cannot be 1 more than a "
                                "multiple of 4" % (len(out) // 3 * 4 + 1))
            padding_started = True
            pads += 1
            continue
        v = _B64_REV[c]
        if v < 0:
            if strict_mode:
                raise Error("Only base64 data is allowed")
            continue
        if strict_mode and padding_started:
            if quad_pos >= 2 and quad_pos + pads >= 4:
                raise Error("Excess data after padding")
            raise Error("Discontinuous padding not allowed")
        pads = 0
        if quad_pos == 0:
            quad_pos = 1
            leftchar = v
        elif quad_pos == 1:
            quad_pos = 2
            out.append(((leftchar << 2) | (v >> 4)) & 255)
            leftchar = v & 15
        elif quad_pos == 2:
            quad_pos = 3
            out.append(((leftchar << 4) | (v >> 2)) & 255)
            leftchar = v & 3
        else:
            quad_pos = 0
            out.append(((leftchar << 6) | v) & 255)
            leftchar = 0
    if quad_pos == 0 or (quad_pos >= 2 and quad_pos + pads >= 4):
        return bytes(out)
    if quad_pos == 1:
        raise Error("Invalid base64-encoded string: number of data characters "
                    "(%d) cannot be 1 more than a multiple of 4"
                    % (len(out) // 3 * 4 + 1))
    raise Error("Incorrect padding")


def b2a_uu(data, *, backtick=False):
    """Uuencode line of data."""
    data = bytes(data)
    if len(data) > 45:
        raise Error("At most 45 bytes at once")

    def enc(v):
        if backtick and v == 0:
            return 96
        return 32 + v

    out = bytearray()
    out.append(enc(len(data) & 63))
    padded = data + b"\0" * ((3 - len(data) % 3) % 3)
    for i in range(0, len(padded), 3):
        v = (padded[i] << 16) | (padded[i + 1] << 8) | padded[i + 2]
        out.append(enc((v >> 18) & 63))
        out.append(enc((v >> 12) & 63))
        out.append(enc((v >> 6) & 63))
        out.append(enc(v & 63))
    out.append(10)
    return bytes(out)


def a2b_uu(data):
    """Decode a line of uuencoded data."""
    s = _ascii_bytes(data)
    if len(s) == 0:
        return b"\0" * 32
    length = (s[0] - 32) & 63
    out = bytearray()
    i = 1
    leftbits = 0
    leftchar = 0
    while len(out) < length:
        if i < len(s) and s[i] not in (10, 13):
            c = s[i]
            if c < 32 or c > 96:
                raise Error("Illegal char")
            v = (c - 32) & 63
        else:
            v = 0
        i += 1
        leftchar = (leftchar << 6) | v
        leftbits += 6
        if leftbits >= 8:
            leftbits -= 8
            out.append((leftchar >> leftbits) & 255)
            leftchar &= (1 << leftbits) - 1
    # Anything left on the line must be whitespace or padding.
    while i < len(s):
        c = s[i]
        if c not in (32, 96, 10, 13):
            raise Error("Trailing garbage")
        i += 1
    return bytes(out)


_CRC32_TABLE = []
for _i in range(256):
    _c = _i
    for _k in range(8):
        if _c & 1:
            _c = 0xEDB88320 ^ (_c >> 1)
        else:
            _c = _c >> 1
    _CRC32_TABLE.append(_c)


def crc32(data, crc=0):
    """Compute CRC-32 incrementally."""
    crc = (~crc) & 0xFFFFFFFF
    for b in bytes(data):
        crc = _CRC32_TABLE[(crc ^ b) & 255] ^ (crc >> 8)
    return (~crc) & 0xFFFFFFFF


def crc_hqx(data, crc):
    """Compute CRC-CCITT incrementally."""
    crc = crc & 0xFFFF
    for b in bytes(data):
        crc ^= b << 8
        for _k in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc


def a2b_qp(data, header=False):
    """Decode a string of qp-encoded data."""
    s = _ascii_bytes(data)
    out = bytearray()
    i = 0
    n = len(s)
    while i < n:
        c = s[i]
        if c == 61:
            i += 1
            if i >= n:
                break
            if s[i] == 10 or s[i] == 13:
                # Soft line break.
                if s[i] != 10:
                    while i < n and s[i] != 10:
                        i += 1
                if i < n:
                    i += 1
            elif s[i] == 61:
                out.append(61)
                i += 1
            elif i + 1 < n and _hexval(s[i]) >= 0 and _hexval(s[i + 1]) >= 0:
                out.append(_hexval(s[i]) * 16 + _hexval(s[i + 1]))
                i += 2
            else:
                out.append(61)
        elif header and c == 95:
            out.append(32)
            i += 1
        else:
            out.append(c)
            i += 1
    return bytes(out)


_UPPER_HEX = b"0123456789ABCDEF"


def b2a_qp(data, quotetabs=False, istext=True, header=False):
    """Encode a string using quoted-printable encoding."""
    data = bytes(data)
    MAXLINESIZE = 76
    crlf = False
    p = data.find(b"\n")
    if p > 0 and data[p - 1] == 13:
        crlf = True
    out = bytearray()
    linelen = 0
    n = len(data)
    i = 0

    def put_quoted(b):
        out.append(61)
        out.append(_UPPER_HEX[b >> 4])
        out.append(_UPPER_HEX[b & 15])

    while i < n:
        c = data[i]
        at_eol = i + 1 == n or data[i + 1] in (10, 13, 0)
        if (c > 126 or c == 61 or (header and c == 95)
                or (c == 46 and linelen == 0 and at_eol)
                or (not istext and (c == 13 or c == 10))
                or ((c == 9 or c == 32) and i + 1 == n)
                or (c < 33 and c != 13 and c != 10
                    and (quotetabs or (not quotetabs and c not in (9, 32))))):
            if linelen + 3 >= MAXLINESIZE:
                out.append(61)
                if crlf:
                    out.append(13)
                out.append(10)
                linelen = 0
            put_quoted(c)
            linelen += 3
            i += 1
        else:
            if istext and (c == 10 or (i + 1 < n and c == 13 and data[i + 1] == 10)):
                linelen = 0
                # Protect against whitespace on end of line.
                if len(out) > 0 and (out[-1] == 32 or out[-1] == 9):
                    ch = out.pop()
                    put_quoted(ch)
                if crlf:
                    out.append(13)
                out.append(10)
                if c == 13:
                    i += 2
                else:
                    i += 1
            else:
                if i + 1 != n and data[i + 1] != 10 and linelen + 1 >= MAXLINESIZE:
                    out.append(61)
                    if crlf:
                        out.append(13)
                    out.append(10)
                    linelen = 0
                linelen += 1
                if header and c == 32:
                    out.append(95)
                else:
                    out.append(c)
                i += 1
    return bytes(out)
