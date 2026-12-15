"""_bz2: the incremental bzip2 compressor and decompressor `bz2` builds on.

`BZ2Compressor` collects what it is given and compresses it on `flush()`;
`BZ2Decompressor` decompresses a stream once all of it has arrived (several
calls to `decompress` can bring it, and `max_length` limits what each call
returns). The errors and the attributes (`eof`, `unused_data`,
`needs_input`) are CPython's.
"""

__zy_c_module__ = True

import _zybz2


def _as_bytes(data):
    if isinstance(data, str):
        raise TypeError("a bytes-like object is required, not 'str'")
    return bytes(data)


class BZ2Compressor:
    def __init__(self, compresslevel=9):
        if compresslevel < 1 or compresslevel > 9:
            raise ValueError("compresslevel must be between 1 and 9")
        self._level = compresslevel
        self._buf = b""
        self._done = False

    def compress(self, data):
        if self._done:
            raise ValueError("Compressor has been flushed")
        self._buf = self._buf + _as_bytes(data)
        return b""

    def flush(self):
        if self._done:
            raise ValueError("Repeated call to flush()")
        self._done = True
        return _zybz2.compress(self._buf, self._level)


class BZ2Decompressor:
    def __init__(self):
        self._buf = b""
        self._out = b""
        self._rest = b""
        self._complete = False
        self.eof = False
        self.unused_data = b""
        self.needs_input = True

    def decompress(self, data, max_length=-1):
        if self.eof:
            raise EOFError("End of stream already reached")
        if self._complete:
            self._rest = self._rest + _as_bytes(data)
        else:
            self._buf = self._buf + _as_bytes(data)
            self._check_header()
            n = _zybz2.stream_len(self._buf)
            if n == 0:
                self.needs_input = True
                return b""
            try:
                self._out = _zybz2.decompress(self._buf[:n])
            except ValueError as e:
                raise OSError(str(e))
            self._rest = self._buf[n:]
            self._buf = b""
            self._complete = True
        if max_length >= 0 and max_length < len(self._out):
            out = self._out[:max_length]
            self._out = self._out[max_length:]
            self.needs_input = False
            return out
        out = self._out
        self._out = b""
        self.eof = True
        self.unused_data = self._rest
        self.needs_input = False
        return out

    def _check_header(self):
        # What bzip2 itself rejects at once: a stream that does not start
        # with "BZh", a level 1-9 and a block or end-of-stream marker.
        b = self._buf
        n = len(b)
        bad = False
        if not b"BZh".startswith(b[:3]):
            bad = True
        elif n >= 4 and not (49 <= b[3] <= 57):
            bad = True
        elif n >= 5:
            tail = b[4:10]
            if not b"1AY&SY".startswith(tail) and not b"\x17rE8P\x90".startswith(tail):
                bad = True
        if bad:
            raise OSError("Invalid data stream")
