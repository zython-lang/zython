"""_codecs: the codec registry and the codecs CPython writes in C.

`register`/`unregister`/`lookup` (the search functions, with CPython's
normalized names and its cache), `register_error`/`lookup_error` (the error
handlers, CPython's built-in ones among them), `encode`/`decode`, and each
codec's functions (`utf_8_encode`, `charmap_decode`...), with CPython's
results and errors. The codecs themselves are the runtime's
(runtime/34_codecs.zig, through `_zycodecs`).
"""

__zy_c_module__ = True

import _zycodecs
import _zyunicode

__all__ = ["ascii_decode", "ascii_encode", "charmap_build", "charmap_decode", "charmap_encode",
           "decode", "encode", "escape_decode", "escape_encode", "latin_1_decode", "latin_1_encode",
           "lookup", "lookup_error", "raw_unicode_escape_decode", "raw_unicode_escape_encode",
           "readbuffer_encode", "register", "register_error", "unicode_escape_decode",
           "unicode_escape_encode", "unregister", "utf_16_be_decode", "utf_16_be_encode",
           "utf_16_decode", "utf_16_encode", "utf_16_ex_decode", "utf_16_le_decode",
           "utf_16_le_encode", "utf_32_be_decode", "utf_32_be_encode", "utf_32_decode",
           "utf_32_encode", "utf_32_ex_decode", "utf_32_le_decode", "utf_32_le_encode",
           "utf_7_decode", "utf_7_encode", "utf_8_decode", "utf_8_encode"]


# ---- The registry ----

_search_path = []
_search_cache = {}
_encodings_imported = False


def _import_encodings():
    # CPython imports the `encodings` package (whose search function goes
    # first) when it starts; here, the first time the registry is used.
    global _encodings_imported
    if not _encodings_imported:
        _encodings_imported = True
        import encodings


def _normalize(encoding):
    # CPython's rule: ASCII letters in lower case, and each run of other
    # characters but `.` one `_` between words.
    out = []
    punct = False
    for c in encoding:
        if ("a" <= c <= "z") or ("0" <= c <= "9") or c == ".":
            if punct and out:
                out.append("_")
            punct = False
            out.append(c)
        elif "A" <= c <= "Z":
            if punct and out:
                out.append("_")
            punct = False
            out.append(chr(ord(c) + 32))
        else:
            punct = True
    return "".join(out)


def register(search_function, /):
    """Register a codec search function."""
    if not callable(search_function):
        raise TypeError("argument must be callable")
    _import_encodings()
    _search_path.append(search_function)


def unregister(search_function, /):
    """Unregister a codec search function and clear the registry's cache."""
    for i in range(len(_search_path)):
        if _search_path[i] is search_function:
            _search_cache.clear()
            del _search_path[i]
            return None
    return None


def lookup(encoding, /):
    """Looks up a codec tuple in the Python codec registry and returns a CodecInfo object."""
    if not isinstance(encoding, str):
        raise TypeError("lookup() argument must be str, not " + type(encoding).__name__)
    _import_encodings()
    key = _normalize(encoding)
    if key in _search_cache:
        return _search_cache[key]
    for func in _search_path:
        result = func(key)
        if result is None:
            continue
        if not isinstance(result, tuple) or len(result) != 4:
            raise TypeError("codec search functions must return 4-tuples")
        _search_cache[key] = result
        return result
    raise LookupError("unknown encoding: " + encoding)


def encode(obj, encoding="utf-8", errors="strict"):
    """Encodes obj using the codec registered for encoding."""
    if not isinstance(encoding, str):
        raise TypeError("encode() argument 'encoding' must be str, not " + type(encoding).__name__)
    result = lookup(encoding)[0](obj, errors)
    if not isinstance(result, tuple) or len(result) != 2:
        raise TypeError("encoder must return a tuple (object, integer)")
    return result[0]


def decode(obj, encoding="utf-8", errors="strict"):
    """Decodes obj using the codec registered for encoding."""
    if not isinstance(encoding, str):
        raise TypeError("decode() argument 'encoding' must be str, not " + type(encoding).__name__)
    result = lookup(encoding)[1](obj, errors)
    if not isinstance(result, tuple) or len(result) != 2:
        raise TypeError("decoder must return a tuple (object,integer)")
    return result[0]


# ---- The error handlers ----

def _bad_exc(exc):
    return TypeError("don't know how to handle " + type(exc).__name__ + " in error callback")


def _hex_escape(c):
    o = ord(c)
    if o < 0x100:
        return "\\x%02x" % o
    if o < 0x10000:
        return "\\u%04x" % o
    return "\\U%08x" % o


def strict_errors(exc, /):
    """Implements the 'strict' error handling, which raises a UnicodeError on coding errors."""
    if isinstance(exc, BaseException):
        raise exc
    raise TypeError("codec must pass exception instance")


def ignore_errors(exc, /):
    """Implements the 'ignore' error handling, which ignores malformed data and continues."""
    if isinstance(exc, (UnicodeEncodeError, UnicodeDecodeError, UnicodeTranslateError)):
        return ("", exc.end)
    raise _bad_exc(exc)


def replace_errors(exc, /):
    """Implements the 'replace' error handling, which replaces malformed data with a replacement marker."""
    if isinstance(exc, UnicodeEncodeError):
        return ("?" * (exc.end - exc.start), exc.end)
    if isinstance(exc, UnicodeDecodeError):
        return ("�", exc.end)
    if isinstance(exc, UnicodeTranslateError):
        return ("�" * (exc.end - exc.start), exc.end)
    raise _bad_exc(exc)


def xmlcharrefreplace_errors(exc, /):
    """Implements the 'xmlcharrefreplace' error handling, which replaces an unencodable character with the appropriate XML character reference."""
    if isinstance(exc, UnicodeEncodeError):
        out = []
        for c in exc.object[exc.start:exc.end]:
            out.append("&#%d;" % ord(c))
        return ("".join(out), exc.end)
    raise _bad_exc(exc)


def backslashreplace_errors(exc, /):
    """Implements the 'backslashreplace' error handling, which replaces malformed data with a backslashed escape sequence."""
    if isinstance(exc, UnicodeDecodeError):
        out = []
        for b in exc.object[exc.start:exc.end]:
            out.append("\\x%02x" % b)
        return ("".join(out), exc.end)
    if isinstance(exc, (UnicodeEncodeError, UnicodeTranslateError)):
        out = []
        for c in exc.object[exc.start:exc.end]:
            out.append(_hex_escape(c))
        return ("".join(out), exc.end)
    raise _bad_exc(exc)


def namereplace_errors(exc, /):
    """Implements the 'namereplace' error handling, which replaces an unencodable character with a \\N{...} escape sequence."""
    if isinstance(exc, UnicodeEncodeError):
        out = []
        for c in exc.object[exc.start:exc.end]:
            name = _zyunicode.name(ord(c))
            out.append("\\N{" + name + "}" if name else _hex_escape(c))
        return ("".join(out), exc.end)
    raise _bad_exc(exc)


def surrogateescape(exc, /):
    if isinstance(exc, UnicodeDecodeError):
        out = []
        for b in exc.object[exc.start:exc.end]:
            if len(out) == 4 or b < 128:
                break
            out.append(chr(0xDC00 + b))
        if not out:
            raise exc
        return ("".join(out), exc.start + len(out))
    if isinstance(exc, UnicodeEncodeError):
        out = bytearray()
        for c in exc.object[exc.start:exc.end]:
            o = ord(c)
            if o < 0xDC80 or o > 0xDCFF:
                raise exc
            out.append(o - 0xDC00)
        return (bytes(out), exc.end)
    raise _bad_exc(exc)


def _standard_encoding(encoding):
    # The UTF codec an encoding name is ("utf-8", "utf-16-le", ...) and its
    # bytes per surrogate, or ("", 0).
    e = encoding.lower()
    if e == "cp_utf8":
        return ("utf-8", 3)
    if not e.startswith("utf"):
        return ("", 0)
    e = e[3:]
    if e.startswith("-") or e.startswith("_"):
        e = e[1:]
    if e == "8":
        return ("utf-8", 3)
    for bits, n in (("16", 2), ("32", 4)):
        if e.startswith(bits):
            rest = e[2:]
            if rest == "":
                return ("utf-" + bits + "-le", n)
            if rest in ("-le", "_le"):
                return ("utf-" + bits + "-le", n)
            if rest in ("-be", "_be"):
                return ("utf-" + bits + "-be", n)
    return ("", 0)


def surrogatepass(exc, /):
    if isinstance(exc, UnicodeEncodeError):
        codec, n = _standard_encoding(exc.encoding)
        if n == 0:
            raise exc
        out = bytearray()
        for c in exc.object[exc.start:exc.end]:
            o = ord(c)
            if o < 0xD800 or o > 0xDFFF:
                raise exc
            if codec == "utf-8":
                out.append(0xE0 | (o >> 12))
                out.append(0x80 | ((o >> 6) & 0x3F))
                out.append(0x80 | (o & 0x3F))
            else:
                out += o.to_bytes(n, "big" if codec.endswith("be") else "little")
        return (bytes(out), exc.end)
    if isinstance(exc, UnicodeDecodeError):
        codec, n = _standard_encoding(exc.encoding)
        if n == 0:
            raise exc
        p = exc.object[exc.start:exc.start + n]
        ch = 0
        if len(p) == n:
            if codec == "utf-8":
                if (p[0] & 0xF0) == 0xE0 and (p[1] & 0xC0) == 0x80 and (p[2] & 0xC0) == 0x80:
                    ch = ((p[0] & 0x0F) << 12) + ((p[1] & 0x3F) << 6) + (p[2] & 0x3F)
            else:
                ch = int.from_bytes(p, "big" if codec.endswith("be") else "little")
        if ch < 0xD800 or ch > 0xDFFF:
            raise exc
        return (chr(ch), exc.start + n)
    raise _bad_exc(exc)


_builtin_errors = {
    "strict": strict_errors,
    "ignore": ignore_errors,
    "replace": replace_errors,
    "xmlcharrefreplace": xmlcharrefreplace_errors,
    "backslashreplace": backslashreplace_errors,
    "namereplace": namereplace_errors,
    "surrogateescape": surrogateescape,
    "surrogatepass": surrogatepass,
}
_error_registry = dict(_builtin_errors)


def register_error(errors, handler, /):
    """Register the specified error handler under the name errors."""
    if not callable(handler):
        raise TypeError("handler must be callable")
    _error_registry[errors] = handler
    _zycodecs.set_error_handler(errors, handler)


def lookup_error(name, /):
    """lookup_error(errors) -> handler"""
    if name in _error_registry:
        return _error_registry[name]
    raise LookupError("unknown error handler name '" + name + "'")


def _unregister_error(errors, /):
    """Un-register the specified error handler for the error handling `errors'."""
    if errors in _builtin_errors:
        raise ValueError("cannot un-register built-in error handler '" + errors + "'")
    if errors in _error_registry:
        del _error_registry[errors]
        _zycodecs.del_error_handler(errors)
        return True
    return False


# ---- The codecs ----

def _text(s, fname):
    if not isinstance(s, str):
        raise TypeError(fname + "() argument 1 must be str, not " + type(s).__name__)
    return s


def _buffer(data):
    # A bytes-like object.
    if isinstance(data, (bytes, bytearray)):
        return data
    if isinstance(data, memoryview):
        return data.tobytes()
    raise TypeError("a bytes-like object is required, not '" + type(data).__name__ + "'")


def _text_or_buffer(data):
    # The decoders that take a text too take its UTF-8 bytes.
    if isinstance(data, str):
        return data.encode("utf-8")
    return _buffer(data)


def utf_8_encode(str, errors=None, /):
    return _zycodecs.encode(_text(str, "utf_8_encode"), "utf-8", errors)


def utf_8_decode(data, errors=None, final=False, /):
    return _zycodecs.decode(_buffer(data), "utf-8", errors, bool(final))


def utf_7_encode(str, errors=None, /):
    return _zycodecs.encode(_text(str, "utf_7_encode"), "utf-7", errors)


def utf_7_decode(data, errors=None, final=False, /):
    return _zycodecs.decode(_buffer(data), "utf-7", errors, bool(final))


def ascii_encode(str, errors=None, /):
    return _zycodecs.encode(_text(str, "ascii_encode"), "ascii", errors)


def ascii_decode(data, errors=None, /):
    return _zycodecs.decode(_buffer(data), "ascii", errors, True)


def latin_1_encode(str, errors=None, /):
    return _zycodecs.encode(_text(str, "latin_1_encode"), "latin-1", errors)


def latin_1_decode(data, errors=None, /):
    return _zycodecs.decode(_buffer(data), "latin-1", errors, True)


def _utf_codec(bits, byteorder):
    # utf-16/utf-32 with a BOM (0), little-endian (< 0) or big-endian (> 0).
    if byteorder == 0:
        return "utf-" + bits
    if byteorder < 0:
        return "utf-" + bits + "-le"
    return "utf-" + bits + "-be"


def _utf_ex_decode(bits, data, errors, byteorder, final):
    data = _buffer(data)
    if byteorder != 0:
        text, n = _zycodecs.decode(data, _utf_codec(bits, byteorder), errors, bool(final))
        return (text, n, byteorder)
    # The BOM, if there is one, says the byte order.
    bom_le = b"\xff\xfe" if bits == "16" else b"\xff\xfe\x00\x00"
    bom_be = b"\xfe\xff" if bits == "16" else b"\x00\x00\xfe\xff"
    found = 0
    if data[:len(bom_le)] == bom_le:
        found = -1
    elif data[:len(bom_be)] == bom_be:
        found = 1
    text, n = _zycodecs.decode(data, "utf-" + bits, errors, bool(final))
    return (text, n, found)


def utf_16_encode(str, errors=None, byteorder=0, /):
    return _zycodecs.encode(_text(str, "utf_16_encode"), _utf_codec("16", byteorder), errors)


def utf_16_le_encode(str, errors=None, /):
    return _zycodecs.encode(_text(str, "utf_16_le_encode"), "utf-16-le", errors)


def utf_16_be_encode(str, errors=None, /):
    return _zycodecs.encode(_text(str, "utf_16_be_encode"), "utf-16-be", errors)


def utf_16_decode(data, errors=None, final=False, /):
    return _zycodecs.decode(_buffer(data), "utf-16", errors, bool(final))


def utf_16_le_decode(data, errors=None, final=False, /):
    return _zycodecs.decode(_buffer(data), "utf-16-le", errors, bool(final))


def utf_16_be_decode(data, errors=None, final=False, /):
    return _zycodecs.decode(_buffer(data), "utf-16-be", errors, bool(final))


def utf_16_ex_decode(data, errors=None, byteorder=0, final=False, /):
    return _utf_ex_decode("16", data, errors, byteorder, final)


def utf_32_encode(str, errors=None, byteorder=0, /):
    return _zycodecs.encode(_text(str, "utf_32_encode"), _utf_codec("32", byteorder), errors)


def utf_32_le_encode(str, errors=None, /):
    return _zycodecs.encode(_text(str, "utf_32_le_encode"), "utf-32-le", errors)


def utf_32_be_encode(str, errors=None, /):
    return _zycodecs.encode(_text(str, "utf_32_be_encode"), "utf-32-be", errors)


def utf_32_decode(data, errors=None, final=False, /):
    return _zycodecs.decode(_buffer(data), "utf-32", errors, bool(final))


def utf_32_le_decode(data, errors=None, final=False, /):
    return _zycodecs.decode(_buffer(data), "utf-32-le", errors, bool(final))


def utf_32_be_decode(data, errors=None, final=False, /):
    return _zycodecs.decode(_buffer(data), "utf-32-be", errors, bool(final))


def utf_32_ex_decode(data, errors=None, byteorder=0, final=False, /):
    return _utf_ex_decode("32", data, errors, byteorder, final)


def unicode_escape_encode(str, errors=None, /):
    return _zycodecs.encode(_text(str, "unicode_escape_encode"), "unicode-escape", errors)


def unicode_escape_decode(data, errors=None, final=True, /):
    return _zycodecs.decode(_text_or_buffer(data), "unicode-escape", errors, bool(final))


def raw_unicode_escape_encode(str, errors=None, /):
    return _zycodecs.encode(_text(str, "raw_unicode_escape_encode"), "raw-unicode-escape", errors)


def raw_unicode_escape_decode(data, errors=None, final=True, /):
    return _zycodecs.decode(_text_or_buffer(data), "raw-unicode-escape", errors, bool(final))


def escape_encode(data, errors=None, /):
    if not isinstance(data, bytes):
        raise TypeError("escape_encode() argument 1 must be bytes, not " + type(data).__name__)
    return (_zycodecs.escape_encode(data), len(data))


def escape_decode(data, errors=None, /):
    return _zycodecs.escape_decode(_text_or_buffer(data), errors)


def readbuffer_encode(data, errors=None, /):
    data = bytes(_text_or_buffer(data))
    return (data, len(data))


class EncodingMap:
    """The table `charmap_build` makes of a full decoding table: each
    character's byte, for `charmap_encode`."""

    def __init__(self, packed):
        self._packed = packed

    def size(self):
        return len(self._packed)


def charmap_build(map, /):
    # CPython's rule: an EncodingMap for a table of 256 characters of the
    # BMP that starts with NUL (and has no other), a dict otherwise.
    fast = len(map) == 256 and map[0] == "\x00"
    if fast:
        for c in map[1:]:
            if c == "\x00" or ord(c) > 0xFFFF:
                fast = False
                break
    if fast:
        return EncodingMap(_zycodecs.charmap_build(map))
    d = {}
    for i in range(len(map)):
        d[ord(map[i])] = i
    return d


def charmap_encode(str, errors=None, mapping=None, /):
    _text(str, "charmap_encode")
    if mapping is None:
        return _zycodecs.encode(str, "latin-1", errors)
    if isinstance(mapping, EncodingMap):
        return _zycodecs.charmap_encode_packed(str, errors, mapping._packed)
    return _zycodecs.charmap_encode(str, errors, mapping)


def charmap_decode(data, errors=None, mapping=None, /):
    data = _buffer(data)
    if mapping is None:
        return _zycodecs.decode(data, "latin-1", errors, True)
    return _zycodecs.charmap_decode(data, errors, mapping)
