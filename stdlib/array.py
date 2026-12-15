"""Zython's `array`: typed arrays of numbers and characters, as CPython's C module has them.

The items are stored as CPython stores them: machine values in a buffer, in the machine's
byte order, packed and unpacked with `struct`; every value is converted and range-checked
for the typecode before it is stored.
"""
import struct
import sys
import warnings
from typing import Any

typecodes = "bBuwhHiIlLqQfd"

_LITTLE = sys.byteorder == "little"
_PREFIX = "<" if _LITTLE else ">"
_MAXSIZE = sys.maxsize

# typecode -> (itemsize, struct code)
_FORMAT = {
    "b": (1, "b"), "B": (1, "B"), "u": (4, "I"), "w": (4, "I"),
    "h": (2, "h"), "H": (2, "H"), "i": (4, "i"), "I": (4, "I"),
    "l": (8, "q"), "L": (8, "Q"), "q": (8, "q"), "Q": (8, "Q"),
    "f": (4, "f"), "d": (8, "d"),
}
# integer typecodes -> (minimum, maximum, text of the range in the errors)
_RANGE = {
    "b": (-128, 127, "signed char"),
    "B": (0, 255, "unsigned byte integer"),
    "h": (-32768, 32767, "signed short integer"),
    "H": (0, 65535, "unsigned short"),
    "i": (-2147483648, 2147483647, "signed integer"),
    "I": (0, 4294967295, "unsigned int"),
    "l": (-9223372036854775808, 9223372036854775807, "long"),
    "L": (0, 18446744073709551615, "unsigned long"),
    "q": (-9223372036854775808, 9223372036854775807, "long long"),
    "Q": (0, 18446744073709551615, "unsigned long long"),
}
# machine format codes of _array_reconstructor: (little endian, big endian)
_MFORMAT = {
    "B": (0, 0), "b": (1, 1), "H": (2, 3), "h": (4, 5), "I": (6, 7), "i": (8, 9),
    "L": (10, 11), "l": (12, 13), "Q": (10, 11), "q": (12, 13), "f": (14, 15), "d": (16, 17),
}


def _index(x):
    if isinstance(x, int):
        return x
    method = getattr(type(x), "__index__", None)
    if method is None:
        raise TypeError("'%s' object cannot be interpreted as an integer" % type(x).__name__)
    return method(x)


def _to_float(x):
    if isinstance(x, float):
        return x
    if isinstance(x, int):
        return float(x)
    method = getattr(type(x), "__float__", None)
    if method is None:
        method = getattr(type(x), "__index__", None)
    if method is None:
        raise TypeError("must be real number, not %s" % type(x).__name__)
    return float(method(x))


def _single(value):
    """A float rounded to the nearest float32, as C's (float) cast does."""
    if value != value or value in (float("inf"), float("-inf")):
        return value
    try:
        return struct.unpack("f", struct.pack("f", value))[0]
    except OverflowError:
        return float("inf") if value > 0 else float("-inf")


def _convert(tc, x):
    """x as an item of an array of typecode tc, or the error CPython raises."""
    if tc in "bBhHiIlLqQ":
        n = _index(x)
        lo, hi, what = _RANGE[tc]
        if n < lo:
            if tc == "I" or tc == "L":
                raise OverflowError("can't convert negative value to unsigned int")
            if tc == "Q":
                raise OverflowError("can't convert negative int to unsigned")
            if tc == "l":
                raise OverflowError("Python int too large to convert to C long")
            if tc == "q":
                raise OverflowError("int too big to convert")
            raise OverflowError("%s is less than minimum" % what)
        if n > hi:
            if tc == "l":
                raise OverflowError("Python int too large to convert to C long")
            if tc == "L":
                raise OverflowError("Python int too large to convert to C unsigned long")
            if tc == "q" or tc == "Q":
                raise OverflowError("int too big to convert")
            raise OverflowError("%s is greater than maximum" % what)
        return int(n)
    if tc == "f":
        return _single(_to_float(x))
    if tc == "d":
        return _to_float(x)
    if not isinstance(x, str):
        raise TypeError("array item must be a unicode character, not %s" % type(x).__name__)
    if len(x) != 1:
        raise TypeError("array item must be a unicode character, not a string of length %d" % len(x))
    return x


def _bytes_like(data):
    if isinstance(data, (bytes, bytearray)):
        return bytes(data)
    if isinstance(data, memoryview):
        return data.tobytes()
    raise TypeError("a bytes-like object is required, not '%s'" % type(data).__name__)


def _typecode_arg(typecode):
    if not isinstance(typecode, str):
        raise TypeError("array() argument 1 must be a unicode character, not %s" % type(typecode).__name__)
    if len(typecode) != 1:
        raise TypeError("array() argument 1 must be a unicode character, not a string of length %d" % len(typecode))
    if typecode not in typecodes:
        raise ValueError("bad typecode (must be b, B, u, w, h, H, i, I, l, L, q, Q, f or d)")
    return str(typecode)


def _pack(tc, values):
    """The bytes of the already converted values."""
    n = len(values)
    code = _FORMAT[tc][1]
    if tc == "u" or tc == "w":
        return bytes(struct.pack(_PREFIX + code * n, *[ord(c) for c in values]))
    return bytes(struct.pack(_PREFIX + code * n, *values))


def _unpack(tc, data):
    """The values stored in the bytes (a whole number of items)."""
    n = len(data) // _FORMAT[tc][0]
    values = list(struct.unpack(_PREFIX + _FORMAT[tc][1] * n, bytes(data)))
    if tc == "u" or tc == "w":
        return [chr(v) for v in values]
    return values


def _is_index(i):
    return isinstance(i, int) or getattr(type(i), "__index__", None) is not None


class array:
    """array(typecode [, initializer]) -> array

    Return a new array whose items are restricted by typecode, and
    initialized from the optional initializer value, which must be a list,
    string or iterable over elements of the appropriate type.
    """

    typecode: str
    itemsize: int
    _b: bytearray

    def __init__(self, typecode, initializer=None):
        tc = _typecode_arg(typecode)
        if tc == "u":
            warnings.warn("The 'u' type code is deprecated and will be removed in Python 3.16",
                          DeprecationWarning, stacklevel=2)
        self.typecode: str = tc
        self.itemsize: int = _FORMAT[tc][0]
        self._b: bytearray = bytearray()
        if initializer is None:
            return
        if isinstance(initializer, array):
            if (initializer.typecode == "u" or initializer.typecode == "w") and tc != "u" and tc != "w":
                raise TypeError("cannot use a unicode array to initialize an array with typecode '%s'" % tc)
            self._put([_convert(tc, item) for item in initializer.tolist()])
        elif isinstance(initializer, str):
            if tc != "u" and tc != "w":
                raise TypeError("cannot use a str to initialize an array with typecode '%s'" % tc)
            self.fromunicode(initializer)
        elif isinstance(initializer, (bytes, bytearray)):
            self.frombytes(initializer)
        else:
            self.extend(initializer)

    # -- internals -----------------------------------------------------------

    def _put(self, values):
        """Replace the contents with these converted values."""
        self._b = bytearray(_pack(self.typecode, values))

    def _fresh(self, values):
        result = array(self.typecode)
        result._put(values)
        return result

    # -- sizes and conversion ------------------------------------------------

    def __len__(self):
        return len(self._b) // self.itemsize

    def __sizeof__(self):
        return 64 + len(self._b)

    def buffer_info(self):
        """Return a tuple (address, length) giving the current memory address and the length in items of the buffer used to hold array's contents."""
        return (id(self._b), len(self._b) // self.itemsize)

    def tolist(self):
        """Convert array to an ordinary list with the same items."""
        return _unpack(self.typecode, self._b)

    def tobytes(self):
        """Convert the array to an array of machine values and return the bytes representation."""
        return bytes(self._b)

    def frombytes(self, buffer, /):
        """Appends items from the string, interpreting it as an array of machine values (as if it had been read from a file using the fromfile() method)."""
        data = _bytes_like(buffer)
        if len(data) % self.itemsize:
            raise ValueError("bytes length not a multiple of item size")
        self._b += data

    def tounicode(self):
        """Extends this array with data from the unicode string ustr."""
        if self.typecode != "u" and self.typecode != "w":
            raise ValueError("tounicode() may only be called on unicode type arrays ('u' or 'w')")
        return "".join(self.tolist())

    def fromunicode(self, ustr, /):
        """Extends this array with data from the unicode string ustr."""
        if self.typecode != "u" and self.typecode != "w":
            raise ValueError("fromunicode() may only be called on unicode type arrays ('u' or 'w')")
        if not isinstance(ustr, str):
            raise TypeError("fromunicode() argument must be str, not %s" % type(ustr).__name__)
        self._b += _pack(self.typecode, list(ustr))

    def fromfile(self, f, n, /):
        """Read n objects from the file object f and append them to the end of the array."""
        n = _index(n)
        if n < 0:
            raise ValueError("negative count")
        data = f.read(n * self.itemsize)
        if not isinstance(data, bytes):
            raise TypeError("read() didn't return bytes")
        whole = len(data) - len(data) % self.itemsize
        self._b += data[:whole]
        if len(data) != n * self.itemsize:
            raise EOFError("read() didn't return enough bytes")

    def tofile(self, f, /):
        """Write all items (as machine values) to the file object f."""
        f.write(bytes(self._b))

    def fromlist(self, lst: Any, /):
        """Append items to array from list."""
        if not isinstance(lst, type([])):
            raise TypeError("arg must be list")
        tc = self.typecode
        self._b += _pack(tc, [_convert(tc, x) for x in lst])

    def byteswap(self):
        """Byteswap all items of the array."""
        size = self.itemsize
        if size == 1:
            return
        data = bytearray(self._b)
        for i in range(0, len(data), size):
            data[i:i + size] = data[i:i + size][::-1]
        self._b = data

    # -- list-like methods ---------------------------------------------------

    def append(self, v, /):
        """Append new value v to the end of the array."""
        self._b += _pack(self.typecode, [_convert(self.typecode, v)])

    def extend(self, bb, /):
        """Append items to the end of the array."""
        tc = self.typecode
        if isinstance(bb, array):
            if bb.typecode != tc:
                raise TypeError("can only extend with array of same kind")
            self._b += bb._b
            return
        for item in bb:
            self._b += _pack(tc, [_convert(tc, item)])

    def insert(self, i, v, /):
        """Insert a new item v into the array before position i."""
        i = _index(i)
        n = len(self)
        value = _convert(self.typecode, v)
        if i < 0:
            i += n
            if i < 0:
                i = 0
        if i > n:
            i = n
        at = i * self.itemsize
        self._b[at:at] = _pack(self.typecode, [value])

    def pop(self, i=-1, /):
        """Return the i-th element and delete it from the array."""
        i = _index(i)
        n = len(self)
        if n == 0:
            raise IndexError("pop from empty array")
        if i < 0:
            i += n
        if i < 0 or i >= n:
            raise IndexError("pop index out of range")
        size = self.itemsize
        value = _unpack(self.typecode, self._b[i * size:(i + 1) * size])[0]
        del self._b[i * size:(i + 1) * size]
        return value

    def remove(self, v, /):
        """Remove the first occurrence of v in the array."""
        items = self.tolist()
        for i in range(len(items)):
            if items[i] == v:
                size = self.itemsize
                del self._b[i * size:(i + 1) * size]
                return
        raise ValueError("array.remove(x): x not in array")

    def index(self, v, start=0, stop=_MAXSIZE, /):
        """Return index of first occurrence of v in the array."""
        items = self.tolist()
        n = len(items)
        start = _index(start)
        stop = _index(stop)
        if start < 0:
            start += n
            if start < 0:
                start = 0
        if stop < 0:
            stop += n
        if stop > n:
            stop = n
        for i in range(start, stop):
            if items[i] == v:
                return i
        raise ValueError("array.index(x): x not in array")

    def count(self, v, /):
        """Return number of occurrences of v in the array."""
        total = 0
        for x in self.tolist():
            if x == v:
                total += 1
        return total

    def reverse(self):
        """Reverse the order of the items in the array."""
        items = self.tolist()
        self._put(items[::-1])

    def clear(self):
        """Remove all items from the array."""
        self._b = bytearray()

    # -- sequence protocol ---------------------------------------------------

    def __iter__(self):
        return iter(self.tolist())

    def __contains__(self, v):
        for x in self.tolist():
            if x == v:
                return True
        return False

    def __getitem__(self, i):
        if isinstance(i, slice):
            items = self.tolist()
            start, stop, step = i.indices(len(items))
            return self._fresh([items[k] for k in range(start, stop, step)])
        if not _is_index(i):
            raise TypeError("array indices must be integers")
        i = _index(i)
        n = len(self)
        if i < 0:
            i += n
        if i < 0 or i >= n:
            raise IndexError("array index out of range")
        size = self.itemsize
        return _unpack(self.typecode, self._b[i * size:(i + 1) * size])[0]

    def __setitem__(self, i, v):
        if isinstance(i, slice):
            if not isinstance(v, array):
                raise TypeError("can only assign array (not \"%s\") to array slice" % type(v).__name__)
            if v.typecode != self.typecode:
                raise TypeError("bad argument type for built-in operation")
            items = v.tolist()
            current = self.tolist()
            start, stop, step = i.indices(len(current))
            if step == 1:
                if stop < start:
                    stop = start
                self._put([current[k] for k in range(start)] + items + [current[k] for k in range(stop, len(current))])
                return
            positions = range(start, stop, step)
            if len(items) != len(positions):
                raise ValueError("attempt to assign array of size %d to extended slice of size %d"
                                 % (len(items), len(positions)))
            for k in range(len(positions)):
                current[positions[k]] = items[k]
            self._put(current)
            return
        if not _is_index(i):
            raise TypeError("array indices must be integers")
        i = _index(i)
        n = len(self)
        if i < 0:
            i += n
        if i < 0 or i >= n:
            raise IndexError("array assignment index out of range")
        size = self.itemsize
        self._b[i * size:(i + 1) * size] = _pack(self.typecode, [_convert(self.typecode, v)])

    def __delitem__(self, i):
        if isinstance(i, slice):
            current = self.tolist()
            start, stop, step = i.indices(len(current))
            drop = set(range(start, stop, step))
            self._put([current[k] for k in range(len(current)) if k not in drop])
            return
        if not _is_index(i):
            raise TypeError("array indices must be integers")
        i = _index(i)
        n = len(self)
        if i < 0:
            i += n
        if i < 0 or i >= n:
            raise IndexError("array assignment index out of range")
        size = self.itemsize
        del self._b[i * size:(i + 1) * size]

    # -- operators -----------------------------------------------------------

    def __add__(self, other):
        if not isinstance(other, array):
            raise TypeError("can only append array (not \"%s\") to array" % type(other).__name__)
        if other.typecode != self.typecode:
            raise TypeError("bad argument type for built-in operation")
        result = array(self.typecode)
        result._b = self._b + other._b
        return result

    def __iadd__(self, other):
        if not isinstance(other, array):
            raise TypeError("can only extend array with array (not \"%s\")" % type(other).__name__)
        if other.typecode != self.typecode:
            raise TypeError("bad argument type for built-in operation")
        self._b += other._b
        return self

    def __mul__(self, n):
        if not _is_index(n):
            raise TypeError("can't multiply sequence by non-int of type '%s'" % type(n).__name__)
        result = array(self.typecode)
        result._b = self._b * _index(n)
        return result

    __rmul__ = __mul__

    def __imul__(self, n):
        if not _is_index(n):
            raise TypeError("can't multiply sequence by non-int of type '%s'" % type(n).__name__)
        self._b = self._b * _index(n)
        return self

    def __eq__(self, other):
        if not isinstance(other, array):
            return NotImplemented
        return self.tolist() == other.tolist()

    def __ne__(self, other):
        if not isinstance(other, array):
            return NotImplemented
        return self.tolist() != other.tolist()

    def __lt__(self, other):
        if not isinstance(other, array):
            return NotImplemented
        return self.tolist() < other.tolist()

    def __le__(self, other):
        if not isinstance(other, array):
            return NotImplemented
        return self.tolist() <= other.tolist()

    def __gt__(self, other):
        if not isinstance(other, array):
            return NotImplemented
        return self.tolist() > other.tolist()

    def __ge__(self, other):
        if not isinstance(other, array):
            return NotImplemented
        return self.tolist() >= other.tolist()

    __hash__ = None

    def __repr__(self):
        tc = self.typecode
        if len(self._b) == 0:
            return "array('%s')" % tc
        if tc == "u" or tc == "w":
            return "array('%s', %r)" % (tc, "".join(self.tolist()))
        return "array('%s', %r)" % (tc, self.tolist())

    def __copy__(self):
        result = array(self.typecode)
        result._b = bytearray(self._b)
        return result

    def __deepcopy__(self, memo, /):
        return self.__copy__()

    def __reduce_ex__(self, protocol, /):
        tc = self.typecode
        if protocol < 3 or tc == "u" or tc == "w":
            return (array, (tc, self.tolist()), None)
        return (_array_reconstructor, (array, tc, _MFORMAT[tc][0 if _LITTLE else 1], bytes(self._b)), None)

    def __reduce__(self):
        return self.__reduce_ex__(2)

    @classmethod
    def __class_getitem__(cls, item):
        return cls


ArrayType = array
array.__module__ = "array"


def _array_reconstructor(arraytype, typecode, mformat_code, items):
    """Internal. Used for pickling support."""
    if not isinstance(arraytype, type) or not issubclass(arraytype, array):
        raise TypeError("first argument must be a type object, not %s" % type(arraytype).__name__)
    if not isinstance(typecode, str) or len(typecode) != 1:
        raise TypeError("array() argument 1 must be a unicode character, not %s" % type(typecode).__name__)
    if typecode not in typecodes:
        raise ValueError("second argument must be a valid typecode")
    if not isinstance(items, bytes):
        raise TypeError("fourth argument should be bytes, not %s" % type(items).__name__)
    if not 0 <= mformat_code <= 21:
        raise ValueError("third argument must be a valid machine format code.")
    codes = {0: "B", 1: "b", 2: "<H", 3: ">H", 4: "<h", 5: ">h", 6: "<I", 7: ">I", 8: "<i", 9: ">i",
             10: "<Q", 11: ">Q", 12: "<q", 13: ">q", 14: "<f", 15: ">f", 16: "<d", 17: ">d"}
    result = arraytype(typecode)
    if mformat_code in codes:
        code = codes[mformat_code]
        size = struct.calcsize(code)
        if len(items) % size:
            raise ValueError("string length not a multiple of item size")
        prefix = code[0] if code[0] in "<>" else "<"
        letter = code[-1]
        values = struct.unpack(prefix + letter * (len(items) // size), items)
        for v in values:
            result.append(v)
        return result
    encoding = {18: "utf-16-le", 19: "utf-16-be", 20: "utf-32-le", 21: "utf-32-be"}[mformat_code]
    result.fromunicode(items.decode(encoding))
    return result
