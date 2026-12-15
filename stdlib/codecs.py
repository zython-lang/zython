"""Codec registry and helpers (`codecs`).

`lookup` (normalized names and `CodecInfo`), `encode`, `decode`,
`getencoder`, `getdecoder`, `getreader`, `getwriter`,
`getincrementalencoder`, `getincrementaldecoder`, `iterencode`,
`iterdecode`, `register_error`, `lookup_error`, `escape_decode`, the byte
order marks (`BOM_UTF8`, `BOM_UTF16_LE`, ...), `open`, and the
`StreamWriter`, `StreamReader` and `StreamReaderWriter` classes for the text
encodings the runtime has (UTF-8, ASCII, Latin-1, UTF-16 and UTF-32 and the
common single-byte code pages).
"""

import _zycodecs
from _codecs import register_error, lookup_error

BOM_UTF8 = b"\xef\xbb\xbf"
BOM_UTF16_LE = b"\xff\xfe"
BOM_UTF16_BE = b"\xfe\xff"
BOM_UTF32_LE = b"\xff\xfe\x00\x00"
BOM_UTF32_BE = b"\x00\x00\xfe\xff"
BOM_LE = BOM_UTF16_LE
BOM_BE = BOM_UTF16_BE
BOM_UTF16 = BOM_UTF16_LE
BOM_UTF32 = BOM_UTF32_LE
BOM = BOM_UTF16_LE

# Aliases (after `_normalize`) -> the codec's name, as CPython reports it.
_NAMES: dict[str, str] = {
    "utf_8": "utf-8", "utf8": "utf-8", "u8": "utf-8", "utf": "utf-8", "cp65001": "utf-8",
    "utf_8_sig": "utf-8-sig", "utf8_sig": "utf-8-sig",
    "ascii": "ascii", "us_ascii": "ascii", "646": "ascii", "us": "ascii",
    "latin_1": "iso8859-1", "latin1": "iso8859-1", "latin": "iso8859-1", "l1": "iso8859-1",
    "iso_8859_1": "iso8859-1", "iso8859_1": "iso8859-1", "8859": "iso8859-1", "cp819": "iso8859-1",
    "utf_16": "utf-16", "utf16": "utf-16", "utf_16_le": "utf-16-le", "utf_16le": "utf-16-le",
    "utf_16_be": "utf-16-be", "utf_16be": "utf-16-be",
    "utf_32": "utf-32", "utf32": "utf-32", "utf_32_le": "utf-32-le", "utf_32be": "utf-32-be",
    "utf_32_be": "utf-32-be", "utf_32le": "utf-32-le",
    "cp1252": "cp1252", "windows_1252": "cp1252",
    "iso_8859_15": "iso8859-15", "iso8859_15": "iso8859-15", "latin9": "iso8859-15", "latin_9": "iso8859-15",
    "idna": "idna", "punycode": "punycode",
}


def _normalize(encoding: str) -> str:
    return str(encoding).strip().lower().replace("-", "_").replace(" ", "_")


class CodecInfo:
    """What `lookup` gives: the codec's name and its functions."""

    def __init__(self, name: str):
        self.name = name

    def encode(self, input, errors="strict"):
        return (str(input).encode(self.name, errors), len(input))

    def decode(self, input, errors="strict"):
        return (bytes(input).decode(self.name, errors), len(input))

    def __repr__(self):
        return "<codecs.CodecInfo object for encoding " + self.name + ">"


def lookup(encoding):
    """The `CodecInfo` of an encoding; LookupError for an unknown one."""
    key = _normalize(encoding)
    if key in _NAMES:
        return CodecInfo(_NAMES[key])
    raise LookupError("unknown encoding: " + str(encoding))


def encode(obj, encoding="utf-8", errors="strict"):
    """`obj` encoded with `encoding`."""
    name = lookup(encoding).name
    if isinstance(obj, bytes):
        return obj
    return str(obj).encode(name, errors)


def decode(obj, encoding="utf-8", errors="strict"):
    """`obj` decoded with `encoding`."""
    name = lookup(encoding).name
    if isinstance(obj, str):
        return obj
    return bytes(obj).decode(name, errors)


def getencoder(encoding):
    return lookup(encoding).encode


def getdecoder(encoding):
    return lookup(encoding).decode


def getreader(encoding):
    """What makes a `StreamReader` of `encoding` for a byte stream."""
    name = lookup(encoding).name

    def reader(stream, errors="strict"):
        r = StreamReader(stream, errors)
        r.encoding = name
        return r
    return reader


def getwriter(encoding):
    """What makes a `StreamWriter` of `encoding` for a byte stream."""
    name = lookup(encoding).name

    def writer(stream, errors="strict"):
        w = StreamWriter(stream, errors)
        w.encoding = name
        return w
    return writer


# The codecs that write a byte order mark first: what they are after it.
_AFTER_BOM = {"utf-16": "utf-16-le", "utf-32": "utf-32-le", "utf-8-sig": "utf-8"}


def getincrementalencoder(encoding):
    """What makes an incremental encoder of `encoding`."""
    name = lookup(encoding).name

    def encoder(errors="strict"):
        return _RuntimeIncrementalEncoder(errors, name)
    return encoder


def getincrementaldecoder(encoding):
    """What makes an incremental decoder of `encoding`."""
    name = lookup(encoding).name

    def decoder(errors="strict"):
        return _RuntimeIncrementalDecoder(errors, name)
    return decoder


def iterencode(iterator, encoding, errors="strict", **kwargs):
    """The texts of `iterator`, encoded one after another."""
    encoder = getincrementalencoder(encoding)(errors)
    for input in iterator:
        output = encoder.encode(input)
        if output:
            yield output
    output = encoder.encode("", True)
    if output:
        yield output


def iterdecode(iterator, encoding, errors="strict", **kwargs):
    """The byte strings of `iterator`, decoded one after another."""
    decoder = getincrementaldecoder(encoding)(errors)
    for input in iterator:
        output = decoder.decode(input)
        if output:
            yield output
    output = decoder.decode(b"", True)
    if output:
        yield output


def register(search_function):
    """Codecs are fixed in a compiled program: accepted and not used."""
    return None


def escape_decode(data, errors=None):
    """Backslash escapes in bytes replaced (`b"a\\\\n"` -> `b"a\\n"`): the
    bytes and how many were read."""
    src = bytes(data)
    out = bytearray()
    n = len(src)
    i = 0
    simple = {110: 10, 116: 9, 114: 13, 39: 39, 34: 34, 92: 92, 97: 7, 98: 8, 102: 12, 118: 11}
    while i < n:
        c = src[i]
        if c != 92 or i + 1 >= n:
            out.append(c)
            i += 1
            continue
        d = src[i + 1]
        if d in simple:
            out.append(simple[d])
            i += 2
        elif d == 10:
            i += 2
        elif d == 120 and i + 3 < n:
            out.append(int(src[i + 2:i + 4].decode("ascii"), 16))
            i += 4
        elif 48 <= d <= 55:
            j = i + 1
            v = 0
            while j < n and j < i + 4 and 48 <= src[j] <= 55:
                v = v * 8 + (src[j] - 48)
                j += 1
            out.append(v & 255)
            i = j
        else:
            out.append(92)
            out.append(d)
            i += 2
    return (bytes(out), n)


def open(filename, mode="r", encoding=None, errors="strict", buffering=-1):
    """A file opened with `encoding` (text) or in binary mode."""
    import warnings
    warnings.warn("codecs.open() is deprecated. Use open() instead.",
                  DeprecationWarning, stacklevel=2)
    import io
    if encoding is not None and "b" not in mode:
        return io.open(filename, mode, encoding=encoding, errors=errors)
    return io.open(filename, mode)


class StreamWriter:
    """Writes text to a byte stream with an encoding."""

    def __init__(self, stream, errors="strict"):
        self.stream = stream
        self.errors = errors
        self.encoding = "utf-8"

    def write(self, obj):
        self.stream.write(str(obj).encode(self.encoding, self.errors))

    def writelines(self, lines):
        for x in lines:
            self.write(x)

    def reset(self):
        pass


class StreamReader:
    """Reads text from a byte stream with an encoding."""

    def __init__(self, stream, errors="strict"):
        self.stream = stream
        self.errors = errors
        self.encoding = "utf-8"

    def read(self, size=-1):
        return self.stream.read().decode(self.encoding, self.errors)

    def readline(self):
        return self.stream.readline().decode(self.encoding, self.errors)

    def reset(self):
        pass


class StreamReaderWriter:
    """A stream read and written through a codec."""

    def __init__(self, stream, reader, writer, errors="strict"):
        self.stream = stream
        self.reader = reader
        self.writer = writer
        self.errors = errors


class IncrementalEncoder(object):
    """
    An IncrementalEncoder encodes an input in multiple steps. The input can
    be passed piece by piece to the encode() method. The IncrementalEncoder
    remembers the state of the encoding process between calls to encode().
    """
    def __init__(self, errors='strict'):
        """
        Creates an IncrementalEncoder instance.

        The IncrementalEncoder may use different error handling schemes by
        providing the errors keyword argument. See the module docstring
        for a list of possible values.
        """
        self.errors = errors
        self.buffer = ""

    def encode(self, input, final=False):
        """
        Encodes input and returns the resulting object.
        """
        raise NotImplementedError

    def reset(self):
        """
        Resets the encoder to the initial state.
        """

    def getstate(self):
        """
        Return the current state of the encoder.
        """
        return 0

    def setstate(self, state):
        """
        Set the current state of the encoder. state must have been
        returned by getstate().
        """

class BufferedIncrementalEncoder(IncrementalEncoder):
    """
    This subclass of IncrementalEncoder can be used as the baseclass for an
    incremental encoder if the encoder must keep some of the output in a
    buffer between calls to encode().
    """
    def __init__(self, errors='strict'):
        IncrementalEncoder.__init__(self, errors)
        # unencoded input that is kept between calls to encode()
        self.buffer = ""

    def _buffer_encode(self, input, errors, final):
        # Overwrite this method in subclasses: It must encode input
        # and return an (output, length consumed) tuple
        raise NotImplementedError

    def encode(self, input, final=False):
        # encode input (taking the buffer into account)
        data = self.buffer + input
        (result, consumed) = self._buffer_encode(data, self.errors, final)
        # keep unencoded input until the next call
        self.buffer = data[consumed:]
        return result

    def reset(self):
        IncrementalEncoder.reset(self)
        self.buffer = ""

    def getstate(self):
        return self.buffer or 0

    def setstate(self, state):
        self.buffer = state or ""

class IncrementalDecoder(object):
    """
    An IncrementalDecoder decodes an input in multiple steps. The input can
    be passed piece by piece to the decode() method. The IncrementalDecoder
    remembers the state of the decoding process between calls to decode().
    """
    def __init__(self, errors='strict'):
        """
        Create an IncrementalDecoder instance.

        The IncrementalDecoder may use different error handling schemes by
        providing the errors keyword argument. See the module docstring
        for a list of possible values.
        """
        self.errors = errors

    def decode(self, input, final=False):
        """
        Decode input and returns the resulting object.
        """
        raise NotImplementedError

    def reset(self):
        """
        Reset the decoder to the initial state.
        """

    def getstate(self):
        """
        Return the current state of the decoder.

        This must be a (buffered_input, additional_state_info) tuple.
        buffered_input must be a bytes object containing bytes that
        were passed to decode() that have not yet been converted.
        additional_state_info must be a non-negative integer
        representing the state of the decoder WITHOUT yet having
        processed the contents of buffered_input.  In the initial state
        and after reset(), getstate() must return (b"", 0).
        """
        return (b"", 0)

    def setstate(self, state):
        """
        Set the current state of the decoder.

        state must have been returned by getstate().  The effect of
        setstate((b"", 0)) must be equivalent to reset().
        """

class BufferedIncrementalDecoder(IncrementalDecoder):
    """
    This subclass of IncrementalDecoder can be used as the baseclass for an
    incremental decoder if the decoder must be able to handle incomplete
    byte sequences.
    """
    def __init__(self, errors='strict'):
        IncrementalDecoder.__init__(self, errors)
        # undecoded input that is kept between calls to decode()
        self.buffer = b""

    def _buffer_decode(self, input, errors, final):
        # Overwrite this method in subclasses: It must decode input
        # and return an (output, length consumed) tuple
        raise NotImplementedError

    def decode(self, input, final=False):
        # decode input (taking the buffer into account)
        data = self.buffer + input
        (result, consumed) = self._buffer_decode(data, self.errors, final)
        # keep undecoded input until the next call
        self.buffer = data[consumed:]
        return result

    def reset(self):
        IncrementalDecoder.reset(self)
        self.buffer = b""

    def getstate(self):
        # additional state info is always 0
        return (self.buffer, 0)

    def setstate(self, state):
        # ignore additional state info
        self.buffer = state[0]


class _RuntimeIncrementalEncoder(IncrementalEncoder):
    """The incremental encoder of a codec of the runtime: a byte order mark
    only at the start."""

    def __init__(self, errors="strict", name="utf-8"):
        IncrementalEncoder.__init__(self, errors)
        self._name = name
        self._started = False

    def encode(self, input, final=False):
        name = _AFTER_BOM.get(self._name, self._name) if self._started else self._name
        self._started = True
        return _zycodecs.encode(input, name, self.errors)[0]

    def reset(self):
        self._started = False


class _RuntimeIncrementalDecoder(BufferedIncrementalDecoder):
    """The incremental decoder of a codec of the runtime: what a piece
    leaves unfinished waits for the next."""

    def __init__(self, errors="strict", name="utf-8"):
        BufferedIncrementalDecoder.__init__(self, errors)
        self._name = name

    def _buffer_decode(self, input, errors, final):
        return _zycodecs.decode(input, self._name, errors, final)
