"""Functions to convert between Python values and C structs.
Python bytes objects are used to hold the data representing the C struct.
The format string (explained below) describes the layout of data
in the C struct.

The optional first format char indicates byte order, size and alignment:
  @: native order, size & alignment (default)
  =: native order, std. size & alignment
  <: little-endian, std. size & alignment
  >: big-endian, std. size & alignment
  !: same as >

The remaining characters indicate types of args and must match exactly;
these can be preceded by a decimal repeat count:
  x: pad byte (no data); c: char; b: signed byte; B: unsigned byte;
  ?: _Bool; h: short; H: unsigned short; i: int; I: unsigned int;
  l: long; L: unsigned long; q: long long; Q: unsigned long long;
  f: float; d: double; e: half-float;
  F: float complex; D: double complex.
Special cases (preceding decimal count indicates length):
  s: byte string (array of char); p: Pascal string (with count byte).
Special cases (only available in native format):
  n: ssize_t; N: size_t;
  P: an integer type that is wide enough to hold a pointer.
Whitespace between formats is ignored.

The variable struct.error is an exception raised on errors.
"""
__all__ = ["Struct", "calcsize", "error", "iter_unpack", "pack", "pack_into", "unpack", "unpack_from"]

import math
import sys


class error(Exception):
    pass


# code -> (standard size, native size, native alignment)
_SIZES = {
    "x": (1, 1, 1), "c": (1, 1, 1), "b": (1, 1, 1), "B": (1, 1, 1), "?": (1, 1, 1),
    "h": (2, 2, 2), "H": (2, 2, 2), "i": (4, 4, 4), "I": (4, 4, 4),
    "l": (4, 8, 8), "L": (4, 8, 8), "q": (8, 8, 8), "Q": (8, 8, 8),
    "n": (8, 8, 8), "N": (8, 8, 8), "e": (2, 2, 2), "f": (4, 4, 4), "d": (8, 8, 8),
    "s": (1, 1, 1), "p": (1, 1, 1), "P": (8, 8, 8),
}


def _native_long():
    # `long` is 32 bits on Windows.
    return 4 if sys.platform == "win32" else 8


def _parse(fmt):
    """(little_endian, native_alignment, [(code, count), ...])."""
    little = sys.byteorder == "little"
    native = True
    i = 0
    if len(fmt) > 0 and fmt[0] in "@=<>!":
        c = fmt[0]
        i = 1
        if c == "@":
            native = True
        else:
            native = False
            if c == "<":
                little = True
            elif c == ">" or c == "!":
                little = False
    items = []
    while i < len(fmt):
        ch = fmt[i]
        if ch == " " or ch == "\t" or ch == "\n":
            i += 1
            continue
        count = 1
        has_count = False
        if ch.isdigit():
            j = i
            while j < len(fmt) and fmt[j].isdigit():
                j += 1
            count = int(fmt[i:j])
            has_count = True
            i = j
            if i >= len(fmt):
                raise error("repeat count given without format specifier")
            ch = fmt[i]
        if ch not in _SIZES:
            raise error("bad char in struct format")
        if not native and (ch == "n" or ch == "N" or ch == "P"):
            raise error("bad char in struct format")
        items.append((ch, count, has_count))
        i += 1
    return (little, native, items)


def _size_of(code, native):
    if native:
        if code == "l" or code == "L":
            return _native_long()
        return _SIZES[code][1]
    return _SIZES[code][0]


def calcsize(fmt):
    """The size in bytes of a struct described by `fmt`."""
    little, native, items = _parse(fmt)
    size = 0
    for code, count, _ in items:
        sz = _size_of(code, native)
        if native and code != "s" and code != "p" and code != "x" and code != "c":
            size = (size + sz - 1) // sz * sz
        if code == "s" or code == "p":
            size += count
        else:
            size += sz * count
    return size


def _int_bytes(v, size, little, signed, code):
    lo = -(1 << (8 * size - 1)) if signed else 0
    hi = (1 << (8 * size - 1)) - 1 if signed else (1 << (8 * size)) - 1
    if v < lo or v > hi:
        if signed:
            raise error("'" + code + "' format requires " + str(lo) + " <= number <= " + str(hi))
        raise error("'" + code + "' format requires 0 <= number <= " + str(hi))
    u = v & ((1 << (8 * size)) - 1)
    out = []
    for k in range(size):
        out.append((u >> (8 * k)) & 255)
    if not little:
        out.reverse()
    return out


def _float_bits(x, ebits, mbits):
    """The IEEE 754 bits of `x` with `ebits` exponent and `mbits` fraction bits."""
    bias = (1 << (ebits - 1)) - 1
    sign = 0
    if math.copysign(1.0, x) < 0:
        sign = 1
        x = -x
    if math.isnan(x):
        return (sign << (ebits + mbits)) | (((1 << ebits) - 1) << mbits) | (1 << (mbits - 1))
    if math.isinf(x):
        return (sign << (ebits + mbits)) | (((1 << ebits) - 1) << mbits)
    if x == 0.0:
        return sign << (ebits + mbits)
    m, e = math.frexp(x)
    # x = m * 2**e with 0.5 <= m < 1.
    exp = e - 1 + bias
    if exp <= 0:
        # Subnormal.
        frac = int(round(math.ldexp(x, bias - 1 + mbits)))
        if frac >= (1 << mbits):
            return (sign << (ebits + mbits)) | (1 << mbits)
        return (sign << (ebits + mbits)) | frac
    frac_f = math.ldexp(m * 2 - 1, mbits)
    frac = int(frac_f)
    rem = frac_f - frac
    if rem > 0.5 or (rem == 0.5 and frac % 2 == 1):
        frac += 1
        if frac == (1 << mbits):
            frac = 0
            exp += 1
    if exp >= (1 << ebits) - 1:
        raise OverflowError("float too large to pack with " + ("e" if ebits == 5 else "f") + " format")
    return (sign << (ebits + mbits)) | (exp << mbits) | frac


def _bits_float(b, ebits, mbits):
    bias = (1 << (ebits - 1)) - 1
    sign = -1.0 if (b >> (ebits + mbits)) & 1 else 1.0
    exp = (b >> mbits) & ((1 << ebits) - 1)
    frac = b & ((1 << mbits) - 1)
    if exp == (1 << ebits) - 1:
        if frac != 0:
            return math.nan
        return sign * math.inf
    if exp == 0:
        return sign * math.ldexp(frac, 1 - bias - mbits)
    return sign * math.ldexp(frac + (1 << mbits), exp - bias - mbits)


def pack(fmt, *values):
    """The bytes for `values` laid out as `fmt` describes."""
    little, native, items = _parse(fmt)
    out = []
    vi = 0
    for code, count, _ in items:
        sz = _size_of(code, native)
        if native and code != "s" and code != "p" and code != "x" and code != "c":
            while len(out) % sz != 0:
                out.append(0)
        if code == "x":
            for _ in range(count):
                out.append(0)
            continue
        if code == "s" or code == "p":
            if vi >= len(values):
                raise error("pack expected more items for packing")
            v = values[vi]
            vi += 1
            if not isinstance(v, (bytes, bytearray)):
                raise error("argument for '" + code + "' must be a bytes object")
            data = bytes(v)
            if code == "p":
                n = min(len(data), count - 1, 255)
                out.append(n)
                for k in range(count - 1):
                    out.append(data[k] if k < n else 0)
            else:
                for k in range(count):
                    out.append(data[k] if k < len(data) else 0)
            continue
        for _ in range(count):
            if vi >= len(values):
                raise error("pack expected " + str(vi + 1) + " items for packing (got " + str(len(values)) + ")")
            v = values[vi]
            vi += 1
            if code == "c":
                b = bytes(v)
                if len(b) != 1:
                    raise error("char format requires a bytes object of length 1")
                out.append(b[0])
            elif code == "?":
                out.append(1 if v else 0)
            elif code == "e" or code == "f" or code == "d":
                eb = 5 if code == "e" else (8 if code == "f" else 11)
                mb = 10 if code == "e" else (23 if code == "f" else 52)
                if not isinstance(v, (int, float)):
                    raise error("required argument is not a float")
                bits = _float_bits(float(v), eb, mb)
                for byte in _int_bytes(bits, sz, little, False, code):
                    out.append(byte)
            else:
                if isinstance(v, float) or isinstance(v, str) or isinstance(v, bytes):
                    raise error("required argument is not an integer")
                signed = code in "bhilqn"
                for byte in _int_bytes(int(v), sz, little, signed, code):
                    out.append(byte)
    if vi != len(values):
        raise error("pack expected " + str(vi) + " items for packing (got " + str(len(values)) + ")")
    return bytes(out)


def pack_into(fmt, buffer, offset, *values):
    """Pack the values into `buffer` at `offset` (the buffer must be writable)."""
    data = pack(fmt, *values)
    size = len(data)
    blen = len(buffer)
    if offset < 0:
        # A negative offset counts from the end, and the data must fit.
        if offset + size > 0:
            raise error("no space to pack " + str(size) + " bytes at offset " + str(offset))
        if offset + blen < 0:
            raise error("offset " + str(offset) + " out of range for " + str(blen) + "-byte buffer")
        offset += blen
    if blen - offset < size:
        raise error("pack_into requires a buffer of at least " + str(size + offset) + " bytes for packing "
                    + str(size) + " bytes at offset " + str(offset) + " (actual buffer size is " + str(blen) + ")")
    buffer[offset:offset + size] = data


def unpack(fmt, buffer):
    """The values packed in `buffer` (exactly `calcsize(fmt)` bytes)."""
    data = bytes(buffer)
    need = calcsize(fmt)
    if len(data) != need:
        raise error("unpack requires a buffer of " + str(need) + " bytes")
    return _unpack_at(fmt, data, 0)


def unpack_from(fmt, buffer, offset=0):
    data = bytes(buffer)
    need = calcsize(fmt)
    if offset < 0:
        if offset + len(data) < 0:
            raise error("offset " + str(offset) + " out of range for " + str(len(data)) + "-byte buffer")
        offset += len(data)
    if len(data) - offset < need:
        raise error("unpack_from requires a buffer of at least " + str(need + offset) + " bytes for unpacking " + str(need) + " bytes at offset " + str(offset) + " (actual buffer size is " + str(len(data)) + ")")
    return _unpack_at(fmt, data, offset)


def _unpack_at(fmt, data, pos):
    little, native, items = _parse(fmt)
    out = []
    start = pos
    for code, count, _ in items:
        sz = _size_of(code, native)
        if native and code != "s" and code != "p" and code != "x" and code != "c":
            while (pos - start) % sz != 0:
                pos += 1
        if code == "x":
            pos += count
            continue
        if code == "s":
            out.append(data[pos:pos + count])
            pos += count
            continue
        if code == "p":
            n = min(data[pos], count - 1)
            out.append(data[pos + 1:pos + 1 + n])
            pos += count
            continue
        for _ in range(count):
            chunk = data[pos:pos + sz]
            pos += sz
            if code == "c":
                out.append(chunk)
                continue
            v = 0
            if little:
                for k in range(sz - 1, -1, -1):
                    v = (v << 8) | chunk[k]
            else:
                for k in range(sz):
                    v = (v << 8) | chunk[k]
            if code == "?":
                out.append(v != 0)
            elif code == "e" or code == "f" or code == "d":
                eb = 5 if code == "e" else (8 if code == "f" else 11)
                mb = 10 if code == "e" else (23 if code == "f" else 52)
                out.append(_bits_float(v, eb, mb))
            else:
                if code in "bhilqn" and v >= (1 << (8 * sz - 1)):
                    v -= 1 << (8 * sz)
                out.append(v)
    return tuple(out)


def iter_unpack(fmt, buffer):
    data = bytes(buffer)
    size = calcsize(fmt)
    if size == 0 or len(data) % size != 0:
        raise error("iterative unpacking requires a buffer of a multiple of " + str(size) + " bytes")
    out = []
    for off in range(0, len(data), size):
        out.append(_unpack_at(fmt, data, off))
    return iter(out)


class Struct:
    """A compiled format: `Struct("<if").pack(1, 2.0)`."""

    def __init__(self, format):
        self.format = format
        self.size = calcsize(format)

    def pack(self, *values):
        return pack(self.format, *values)

    def pack_into(self, buffer, offset, *values):
        return pack_into(self.format, buffer, offset, *values)

    def unpack(self, buffer):
        return unpack(self.format, buffer)

    def unpack_from(self, buffer, offset=0):
        return unpack_from(self.format, buffer, offset)

    def iter_unpack(self, buffer):
        return iter_unpack(self.format, buffer)


def _clearcache():
    """Clear the internal cache."""
    return None
