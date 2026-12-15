"""zlib: deflate compression (the zlib and gzip formats, or raw streams).

`compress`/`decompress`, the incremental `compressobj`/`decompressobj`, and
the `crc32`/`adler32` checksums, as in CPython. The streams are standard
deflate: anything zlib writes, this reads, and the other way round.
"""

import _zyzlib

MAX_WBITS = 15
DEFLATED = 8
DEF_MEM_LEVEL = 8
DEF_BUF_SIZE = 16384
Z_NO_COMPRESSION = 0
Z_BEST_SPEED = 1
Z_BEST_COMPRESSION = 9
Z_DEFAULT_COMPRESSION = -1
Z_FILTERED = 1
Z_HUFFMAN_ONLY = 2
Z_RLE = 3
Z_FIXED = 4
Z_DEFAULT_STRATEGY = 0
Z_NO_FLUSH = 0
Z_PARTIAL_FLUSH = 1
Z_SYNC_FLUSH = 2
Z_FULL_FLUSH = 3
Z_FINISH = 4
Z_BLOCK = 5
Z_TREES = 6
ZLIB_VERSION = "1.3.1"
ZLIB_RUNTIME_VERSION = "1.3.1"


class error(Exception):
    pass


def _container(wbits):
    """0 raw, 1 zlib, 2 gzip; 3 is "zlib or gzip, by the header"."""
    if wbits < 0:
        if wbits < -15 or wbits > -8:
            raise ValueError("Invalid initialization option")
        return 0
    if wbits == 0 or (8 <= wbits <= 15):
        return 1
    if 24 <= wbits <= 31:
        return 2
    if 40 <= wbits <= 47:
        return 3
    raise ValueError("Invalid initialization option")


def _as_bytes(data):
    if isinstance(data, str):
        raise TypeError("a bytes-like object is required, not 'str'")
    return bytes(data)


def compress(data, /, level=-1, wbits=15):
    c = _container(wbits)
    if c == 3:
        raise ValueError("Invalid initialization option")
    try:
        return _zyzlib.compress(_as_bytes(data), level, c)
    except ValueError as e:
        raise error(str(e))


def _decompress_any(data, c):
    if c == 3:
        c = 2 if data[:2] == b"\x1f\x8b" else 1
    try:
        return _zyzlib.decompress(data, c)
    except ValueError as e:
        raise error(str(e))


def decompress(data, /, wbits=15, bufsize=16384):
    return _decompress_any(_as_bytes(data), _container(wbits))


def crc32(data, value=0, /):
    return _zyzlib.crc32(_as_bytes(data), value & 0xFFFFFFFF)


def adler32(data, value=1, /):
    return _zyzlib.adler32(_as_bytes(data), value & 0xFFFFFFFF)


class _Compress:
    """What `compressobj()` returns: the data is compressed when flushed."""

    def __init__(self, level, wbits):
        self._level = level
        self._container = _container(wbits)
        self._buf = b""
        self._done = False

    def compress(self, data):
        if self._done:
            raise error("Error -2 while compressing data: inconsistent stream state")
        self._buf = self._buf + _as_bytes(data)
        return b""

    def flush(self, mode=Z_FINISH):
        if mode == Z_NO_FLUSH:
            return b""
        if self._done:
            return b""
        self._done = True
        return _zyzlib.compress(self._buf, self._level, self._container)

    def copy(self):
        c = _Compress(self._level, 15)
        c._container = self._container
        c._buf = self._buf
        c._done = self._done
        return c


class _Inflater:
    """A stream inflated as its data comes (`_zyzlib.inflate*`): each call
    gives what the data it was given lets out, as zlib does. "zlib or gzip,
    by the header" (wbits 32 + n) is decided by the first two bytes."""

    def __init__(self, wbits):
        self._container = _container(wbits)
        self._pending = b""
        self._id = -1
        if self._container != 3:
            self._id = _zyzlib.inflate_new(self._container)

    def feed(self, data, max_length):
        data = _as_bytes(data)
        if self._id < 0:
            data = self._pending + data
            if len(data) < 2:
                self._pending = data
                return b""
            self._pending = b""
            self._container = 2 if data[:2] == b"\x1f\x8b" else 1
            self._id = _zyzlib.inflate_new(self._container)
        try:
            return _zyzlib.inflate(self._id, data, max_length)
        except ValueError as e:
            raise error(str(e))

    def eof(self):
        return self._id >= 0 and _zyzlib.inflate_eof(self._id) == 1

    def unused(self):
        """What follows the stream's end; its memory is given back then."""
        if self._id < 0:
            return b""
        rest = _zyzlib.inflate_unused(self._id)
        _zyzlib.inflate_free(self._id)
        return rest

    def tail(self):
        return _zyzlib.inflate_tail(self._id) if self._id >= 0 else b""

    def copy(self):
        c = _Inflater.__new__(_Inflater)
        c._container = self._container
        c._pending = self._pending
        c._id = _zyzlib.inflate_copy(self._id) if self._id >= 0 else -1
        return c


class _Decompress:
    """What `decompressobj()` returns: what each call's data lets out."""

    def __init__(self, wbits):
        self._z = _Inflater(wbits)
        self.unused_data = b""
        self.unconsumed_tail = b""
        self.eof = False

    def decompress(self, data, max_length=0):
        if max_length < 0:
            raise ValueError("max_length must be non-negative")
        if self.eof:
            self.unused_data = self.unused_data + _as_bytes(data)
            return b""
        out = self._z.feed(data, max_length)
        self.unconsumed_tail = self._z.tail()
        if self._z.eof():
            self.eof = True
            self.unused_data = self._z.unused()
        return out

    def flush(self, length=DEF_BUF_SIZE):
        if self.eof:
            return b""
        # (What the decoder still holds, with all the input it has.)
        out = self._z.feed(self.unconsumed_tail, 0)
        self.unconsumed_tail = b""
        if self._z.eof():
            self.eof = True
            self.unused_data = self._z.unused()
        return out

    def copy(self):
        d = _Decompress.__new__(_Decompress)
        # (An ended stream's decoder is not used again.)
        d._z = self._z if self.eof else self._z.copy()
        d.unused_data = self.unused_data
        d.unconsumed_tail = self.unconsumed_tail
        d.eof = self.eof
        return d


class _ZlibDecompressor:
    """One stream's decompressor with the interface of bz2's and lzma's
    (gzip's reader): `decompress(data, max_length)`, `eof`, `needs_input`,
    `unused_data`; what is not handed out (`max_length`) is kept."""

    def __init__(self, wbits=MAX_WBITS, zdict=b""):
        self._z = _Inflater(wbits)
        self._in = b""
        self.eof = False
        self.needs_input = True
        self.unused_data = b""

    def decompress(self, data, max_length=-1):
        if self.eof:
            raise EOFError("End of stream already reached")
        limit = 0 if max_length is None or max_length < 0 else max_length
        if limit == 0 and max_length == 0:
            self._in = self._in + _as_bytes(data)
            self.needs_input = False
            return b""
        out = self._z.feed(self._in + _as_bytes(data), limit)
        self._in = self._z.tail()
        if self._z.eof():
            self.eof = True
            self.needs_input = False
            self.unused_data = self._z.unused()
        else:
            # (More input is needed when what was given is all in and the
            # output did not reach the limit.)
            self.needs_input = not self._in and (limit == 0 or len(out) < limit)
        return out


def compressobj(level=-1, method=DEFLATED, wbits=MAX_WBITS, memLevel=DEF_MEM_LEVEL, strategy=Z_DEFAULT_STRATEGY, zdict=None):
    if level < -1 or level > 9:
        raise ValueError("Invalid initialization option")
    return _Compress(level, wbits)


def decompressobj(wbits=MAX_WBITS, zdict=b""):
    return _Decompress(wbits)
