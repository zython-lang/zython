"""memoryview: a view of the bytes of a `bytes` or `bytearray` object.

The view shares memory with the object: writing through a view of a
`bytearray` changes the `bytearray`, and slicing a view gives another view of
the same memory. The compiler imports this module when a program uses
`memoryview`.
"""


def _is_array(obj):
    return hasattr(obj, "typecode") and hasattr(obj, "itemsize") and hasattr(obj, "_b")


class memoryview:
    """`memoryview(obj)` over a `bytes`, `bytearray`, or `array.array` object."""

    def __init__(self, obj, _start=0, _stop=-1, _readonly=False):
        # A `bytes` object never changes, so the view can hold a copy; a
        # `bytearray` or `array.array` is shared, so writes go both ways.
        # A view of a view shares the same memory and keeps its rights.
        if isinstance(obj, memoryview):
            self.obj = obj.obj
            self.readonly = obj.readonly or _readonly
            self._start = obj._start + _start
            self._stop = obj._stop if _stop < 0 else obj._start + _stop
            self.format = obj.format
            self.itemsize = obj.itemsize
            self.ndim = obj.ndim
            self._is_array = obj._is_array
            return
        if isinstance(obj, bytearray):
            self.obj = obj
            self.readonly = _readonly
            self.format = "B"
            self.itemsize = 1
            self._is_array = False
        elif isinstance(obj, bytes):
            self.obj = bytearray(obj)
            self.readonly = True
            self.format = "B"
            self.itemsize = 1
            self._is_array = False
        elif _is_array(obj):
            self.obj = obj
            self.readonly = _readonly
            self.format = getattr(obj, "typecode")
            self.itemsize = getattr(obj, "itemsize")
            self._is_array = True
        else:
            raise TypeError("memoryview: a bytes-like object is required, not '%s'" % type(obj).__name__)
        self._start = _start
        self._stop = len(obj) if _stop < 0 else _stop
        self.ndim = 1

    @property
    def nbytes(self):
        return (self._stop - self._start) * self.itemsize

    @property
    def shape(self):
        return (self._stop - self._start,)

    @property
    def strides(self):
        return (self.itemsize,)

    @property
    def suboffsets(self):
        return ()

    @property
    def contiguous(self):
        return True

    @property
    def c_contiguous(self):
        return True

    @property
    def f_contiguous(self):
        return True

    def __len__(self):
        return self._stop - self._start

    def _index(self, i):
        n = self._stop - self._start
        if i < 0:
            i += n
        if i < 0 or i >= n:
            raise IndexError("index out of bounds on dimension 1")
        return self._start + i

    def __getitem__(self, i):
        if isinstance(i, slice):
            start, stop, step = i.indices(self._stop - self._start)
            if step == 1:
                if stop < start:
                    stop = start
                return memoryview(self.obj, self._start + start, self._start + stop, self.readonly)
            data = self.obj[self._start:self._stop][start:stop:step]
            if self._is_array:
                return memoryview(data, 0, -1, self.readonly)
            return memoryview(bytearray(data), 0, -1, self.readonly)
        return self.obj[self._index(i)]

    def __setitem__(self, i, value):
        if self.readonly:
            raise TypeError("cannot modify read-only memory")
        if isinstance(i, slice):
            start, stop, step = i.indices(self._stop - self._start)
            k = start
            for b in value:
                if (step > 0 and k >= stop) or (step < 0 and k <= stop):
                    raise ValueError("memoryview assignment: lvalue and rvalue have different structures")
                self.obj[self._start + k] = b
                k += step
            if (step > 0 and k < stop) or (step < 0 and k > stop):
                raise ValueError("memoryview assignment: lvalue and rvalue have different structures")
        else:
            self.obj[self._index(i)] = value

    def tobytes(self):
        if self._is_array:
            return bytes(getattr(self.obj, "_b")[self._start * self.itemsize:self._stop * self.itemsize])
        return bytes(self.obj[self._start:self._stop])

    def toreadonly(self):
        return memoryview(self.obj, self._start, self._stop, True)

    def tolist(self):
        return list(self.obj[self._start:self._stop])

    def hex(self):
        return self.tobytes().hex()

    def __bytes__(self):
        return self.tobytes()

    def __iter__(self):
        return iter(self.tolist())

    def __eq__(self, other):
        if isinstance(other, memoryview):
            return self.tobytes() == other.tobytes()
        return self.tobytes() == bytes(other)

    def cast(self, fmt):
        if fmt != "B" and fmt != "b" and fmt != "c":
            raise ValueError("memoryview: only the byte formats 'B', 'b' and 'c' are supported")
        if self._is_array:
            return memoryview(getattr(self.obj, "_b"), self._start * self.itemsize, self._stop * self.itemsize, self.readonly)
        return self

    def release(self):
        pass

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return False
