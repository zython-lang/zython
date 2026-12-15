"""Reference implementation of `zython.lowlevel` for CPython (on ctypes).

It lets the test programs run under CPython too, so their output can be
compared. `addr()` cannot point at a Python variable, so it is not here.
"""
import ctypes

_CTYPES = {
    "int": ctypes.c_int64, "i64": ctypes.c_int64, "i32": ctypes.c_int32,
    "i16": ctypes.c_int16, "i8": ctypes.c_int8, "u64": ctypes.c_uint64,
    "u32": ctypes.c_uint32, "u16": ctypes.c_uint16, "u8": ctypes.c_uint8,
    "float": ctypes.c_double, "f64": ctypes.c_double, "f32": ctypes.c_float,
    "bool": ctypes.c_bool,
}


def _ctype(t):
    name = t if isinstance(t, str) else getattr(t, "__name__", str(t))
    return _CTYPES[name]


class _PtrType:
    def __init__(self, t):
        self.ct = _ctype(t)

    def __call__(self, arg=None):
        if arg is None:
            return _Ptr(self.ct, 0)
        if isinstance(arg, _Ptr):
            return _Ptr(self.ct, arg._addr)
        n = int(arg)
        if n <= 0:
            return _Ptr(self.ct, 0)
        buf = (self.ct * n)()
        p = _Ptr(self.ct, ctypes.addressof(buf))
        p._keep = buf
        _live[p._addr] = buf
        return p

    def at(self, address):
        return _Ptr(self.ct, int(address))

    def stack(self, n, zero=True):
        return self(n)


_live = {}


class _Ptr:
    def __init__(self, ct, address):
        self.ct = ct
        self._addr = address

    def _at(self, i):
        if self._addr == 0:
            raise ValueError("NULL pointer access")
        return self.ct.from_address(self._addr + i * ctypes.sizeof(self.ct))

    def __getitem__(self, i):
        v = self._at(i).value
        return float(v) if isinstance(v, float) else v

    def __setitem__(self, i, v):
        if issubclass(self.ct, (ctypes.c_float, ctypes.c_double)):
            self._at(i).value = float(v)
        elif self.ct is ctypes.c_bool:
            self._at(i).value = bool(v)
        else:
            bits = ctypes.sizeof(self.ct) * 8
            v = int(v) & ((1 << bits) - 1)
            if self.ct(-1).value < 0 and v >= 1 << (bits - 1):
                v -= 1 << bits
            self._at(i).value = v

    def __add__(self, k):
        return _Ptr(self.ct, self._addr + int(k) * ctypes.sizeof(self.ct) if self._addr else 0)

    def __sub__(self, other):
        if isinstance(other, _Ptr):
            return (self._addr - other._addr) // ctypes.sizeof(self.ct)
        return _Ptr(self.ct, self._addr - int(other) * ctypes.sizeof(self.ct) if self._addr else 0)

    def __eq__(self, other):
        return isinstance(other, _Ptr) and self._addr == other._addr

    def __ne__(self, other):
        return not self == other

    def __bool__(self):
        return self._addr != 0

    def __hash__(self):
        return hash(self._addr)

    def address(self):
        return self._addr

    def free(self):
        _live.pop(self._addr, None)

    def __str__(self):
        return "<Ptr 0x%x>" % self._addr

    __repr__ = __str__


class _PtrFactory:
    def __getitem__(self, t):
        return _PtrType(t)


Ptr = _PtrFactory()


def sizeof(t):
    return ctypes.sizeof(_ctype(t))


def noalias(*names):
    """`@noalias` / `@noalias("a", "b")`: a promise to the compiler (the
    `Ptr` parameters do not overlap); the function itself, unchanged."""
    if len(names) == 1 and callable(names[0]):
        return names[0]
    return lambda f: f


def simd(it):
    """`for v in simd(range(n))`: the loop itself (Zython may run it in
    SIMD lanes, its floating-point arithmetic reordered)."""
    return it


def prefetch(p):
    pass


def free(p):
    p.free()


def addr(x):
    raise NotImplementedError("addr() needs compiled code (Zython)")


class _Machine(str):
    """A machine type: its name (what annotations and `Ptr[...]` take), and
    called, the conversion to it (`f32(x)`: the nearest float32; `i32(x)`:
    the integer modulo its width, as C converts)."""

    def __call__(self, x):
        if self == "f32":
            return ctypes.c_float(x).value
        if self == "f64":
            return float(x)
        bits = int(self[1:])
        v = int(x) & ((1 << bits) - 1)
        if self[0] == "i" and v >= 1 << (bits - 1):
            v -= 1 << bits
        return v


# The machine types, as names a program can import.
i8, i16, i32, i64 = _Machine("i8"), _Machine("i16"), _Machine("i32"), _Machine("i64")
u8, u16, u32, u64 = _Machine("u8"), _Machine("u16"), _Machine("u32"), _Machine("u64")
f32, f64 = _Machine("f32"), _Machine("f64")
# Every other width: `i1` ... `i255` and `u1` ... `u255`, and `Int[N]`/`UInt[N]`.
for _n in range(1, 256):
    globals()["i%d" % _n] = globals().get("i%d" % _n, _Machine("i%d" % _n))
    globals()["u%d" % _n] = globals().get("u%d" % _n, _Machine("u%d" % _n))


class _WidthFactory:
    def __init__(self, prefix):
        self.prefix = prefix

    def __getitem__(self, n):
        return "%s%d" % (self.prefix, n)


Int = _WidthFactory("i")
UInt = _WidthFactory("u")


def wrap(t, v):
    """`v` truncated to the integer type `t`, as a C cast does."""
    name = t if isinstance(t, str) else getattr(t, "__name__", str(t))
    bits = int(name[1:])
    v = int(v) & ((1 << bits) - 1)
    if name[0] == "i" and v >> (bits - 1):
        v -= 1 << bits
    return v


import math as _math
import struct as _struct


def _norm(ct, v):
    """`v` as the machine type `ct` keeps it."""
    if ct in (ctypes.c_float,):
        return _struct.unpack("f", _struct.pack("f", float(v)))[0]
    if ct in (ctypes.c_double,):
        return float(v)
    if ct is ctypes.c_bool:
        return bool(v)
    return ct(int(v)).value


class _VecType:
    def __init__(self, args):
        t, n = args
        self.ct = _ctype(t)
        self.n = n

    def __call__(self, x):
        if isinstance(x, _Vec):
            lanes = x.lanes
        elif isinstance(x, (list, tuple)):
            lanes = list(x[: self.n]) + [0] * (self.n - len(x))
        else:
            lanes = [x] * self.n
        return _Vec(self.ct, [_norm(self.ct, v) for v in lanes])

    def load(self, p):
        return _Vec(self.ct, [_norm(self.ct, p[i]) for i in range(self.n)])


class _Vec:
    def __init__(self, ct, lanes):
        self.ct = ct
        self.lanes = lanes

    def _other(self, o):
        return o.lanes if isinstance(o, _Vec) else [o] * len(self.lanes)

    def _map(self, o, f, ct=None):
        ct = ct or self.ct
        return _Vec(ct, [_norm(ct, f(a, b)) for a, b in zip(self.lanes, self._other(o))])

    def _isf(self):
        return self.ct in (ctypes.c_float, ctypes.c_double)

    def __add__(self, o): return self._map(o, lambda a, b: a + b)
    def __radd__(self, o): return self._map(o, lambda a, b: b + a)
    def __sub__(self, o): return self._map(o, lambda a, b: a - b)
    def __rsub__(self, o): return self._map(o, lambda a, b: b - a)
    def __mul__(self, o): return self._map(o, lambda a, b: a * b)
    def __rmul__(self, o): return self._map(o, lambda a, b: b * a)

    def __truediv__(self, o):
        if self._isf():
            return self._map(o, lambda a, b: a / b)
        return self._map(o, lambda a, b: int(a / b))

    def __floordiv__(self, o):
        if self._isf():
            return self._map(o, lambda a, b: _math.floor(a / b))
        return self._map(o, lambda a, b: a // b)

    def __mod__(self, o): return self._map(o, lambda a, b: a % b)
    def __and__(self, o): return self._map(o, lambda a, b: a & b)
    def __or__(self, o): return self._map(o, lambda a, b: a | b)
    def __xor__(self, o): return self._map(o, lambda a, b: a ^ b)
    def __lt__(self, o): return self._map(o, lambda a, b: a < b, ctypes.c_bool)
    def __gt__(self, o): return self._map(o, lambda a, b: a > b, ctypes.c_bool)
    def __le__(self, o): return self._map(o, lambda a, b: a <= b, ctypes.c_bool)
    def __ge__(self, o): return self._map(o, lambda a, b: a >= b, ctypes.c_bool)
    def __eq__(self, o): return self._map(o, lambda a, b: a == b, ctypes.c_bool)
    def __ne__(self, o): return self._map(o, lambda a, b: a != b, ctypes.c_bool)
    def __neg__(self): return _Vec(self.ct, [_norm(self.ct, -a) for a in self.lanes])
    def __getitem__(self, i): return self.lanes[i]
    def sum(self): return _norm(self.ct, sum(self.lanes)) if self._isf() else _norm(self.ct, sum(self.lanes))
    def min(self): return min(self.lanes)
    def max(self): return max(self.lanes)
    def any(self): return any(self.lanes)
    def all(self): return all(self.lanes)
    def tolist(self): return list(self.lanes)

    def _sat(self, o, f):
        bits = ctypes.sizeof(self.ct) * 8
        signed = self.ct(-1).value < 0
        lo, hi = (-(1 << (bits - 1)), (1 << (bits - 1)) - 1) if signed else (0, (1 << bits) - 1)
        return _Vec(self.ct, [max(lo, min(hi, f(a, b))) for a, b in zip(self.lanes, self._other(o))])

    def add_sat(self, o): return self._sat(o, lambda a, b: a + b)
    def sub_sat(self, o): return self._sat(o, lambda a, b: a - b)
    def abs(self): return _Vec(self.ct, [_norm(self.ct, abs(a)) for a in self.lanes])
    def sqrt(self): return _Vec(self.ct, [_norm(self.ct, _math.sqrt(a)) for a in self.lanes])
    def floor(self): return _Vec(self.ct, [_norm(self.ct, _math.floor(a)) for a in self.lanes])
    def ceil(self): return _Vec(self.ct, [_norm(self.ct, _math.ceil(a)) for a in self.lanes])

    def store(self, p):
        for i, v in enumerate(self.lanes):
            p[i] = v

    def __str__(self):
        return "Vec([" + ", ".join(repr(float(v)) if self._isf() else repr(v) for v in self.lanes) + "])"

    __repr__ = __str__


class _VecFactory:
    def __getitem__(self, args):
        return _VecType(args)


Vec = _VecFactory()


def select(mask, a, b):
    bl = b.lanes if isinstance(b, _Vec) else [b] * len(a.lanes)
    return _Vec(a.ct, [_norm(a.ct, x if m else y) for m, x, y in zip(mask.lanes, a.lanes, bl)])


class _StaticFactory:
    def __getitem__(self, t):
        return t


# `n: Static[int]`: in CPython just the type; `static_range` is `range`.
Static = _StaticFactory()
# `x: ThreadLocal[i64] = 0`: in CPython just the type (one copy).
ThreadLocal = _StaticFactory()
static_range = range
