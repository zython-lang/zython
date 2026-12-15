"""_random: the Mersenne Twister that `random.Random` is built on.

In CPython this is C (Modules/_randommodule.c). It is MT19937 with CPython's
seeding (`init_by_array` over the 32-bit words of `abs(seed)`), `random()`
from two 32-bit draws (53 bits), `getrandbits(k)` from the high bits of
consecutive draws, and a state of 624 words and an index, so a seed gives
the sequence CPython gives.
"""

__zy_c_module__ = True

import os

_N = 624
_M = 397
_MASK = 0xFFFFFFFF
_UPPER = 0x80000000
_LOWER = 0x7FFFFFFF
_MATRIX_A = 0x9908B0DF


def _mul32(a, b):
    # a * b modulo 2**32 without a product wider than 48 bits.
    return ((((a >> 16) * b) & 0xFFFF) << 16) + (a & 0xFFFF) * b & _MASK


class Random:
    """Random() -> create a random number generator with its own internal state."""

    _index = _N + 1

    def __new__(cls, *args, **kwargs):
        if cls is Random and kwargs:
            raise TypeError("Random() takes no keyword arguments")
        if len(args) > 1:
            raise TypeError("Random() requires 0 or 1 argument")
        self = object.__new__(cls)
        if len(args) == 1:
            self.seed(args[0])
        else:
            self._seed_from_os()
        return self

    def __init__(self, x=0):
        # The generator is made and seeded by __new__, as in CPython.
        pass

    def _init_genrand(self, s):
        mt = [0] * _N
        self._mt = mt
        mt[0] = s & _MASK
        i = 1
        while i < _N:
            prev = mt[i - 1]
            mt[i] = (_mul32(1812433253, prev ^ (prev >> 30)) + i) & _MASK
            i += 1
        self._index = _N

    def _init_by_array(self, key):
        self._init_genrand(19650218)
        mt = self._mt
        key_length = len(key)
        i = 1
        j = 0
        k = _N if _N > key_length else key_length
        while k > 0:
            prev = mt[i - 1]
            mt[i] = ((mt[i] ^ _mul32(prev ^ (prev >> 30), 1664525)) + key[j] + j) & _MASK
            i += 1
            j += 1
            if i >= _N:
                mt[0] = mt[_N - 1]
                i = 1
            if j >= key_length:
                j = 0
            k -= 1
        k = _N - 1
        while k > 0:
            prev = mt[i - 1]
            mt[i] = ((mt[i] ^ _mul32(prev ^ (prev >> 30), 1566083941)) - i) & _MASK
            i += 1
            if i >= _N:
                mt[0] = mt[_N - 1]
                i = 1
            k -= 1
        mt[0] = _UPPER

    def _seed_from_os(self):
        # No seed: the operating system's randomness.
        self._seed_int(int.from_bytes(os.urandom(32), "little"))

    def seed(self, n=None):
        """seed([n]) -> None.

        Defaults to use urandom and falls back to a combination
        of the current time and the process identifier.
        """
        if n is None:
            self._seed_from_os()
        elif isinstance(n, int):
            self._seed_int(n)
        else:
            h = hash(n)
            if h < 0:
                h += 1 << 64
            self._seed_int(h)

    def _seed_int(self, n):
        v = n
        if v < 0:
            v = -v
        # The 32-bit words of v, least significant first (through bytes: a
        # `v & mask` of a big int is not narrowed back to a small one).
        nwords = (v.bit_length() + 31) // 32
        if nwords == 0:
            nwords = 1
        raw = v.to_bytes(nwords * 4, "little")
        key = []
        i = 0
        while i < nwords:
            key.append(int.from_bytes(raw[i * 4:i * 4 + 4], "little"))
            i += 1
        self._init_by_array(key)

    def _next32(self):
        if self._index >= _N:
            self._twist()
        mt = self._mt
        y = mt[self._index]
        self._index += 1
        y ^= y >> 11
        y ^= (y << 7) & 0x9D2C5680
        y ^= (y << 15) & 0xEFC60000
        y ^= y >> 18
        return y

    def _twist(self):
        if self._index > _N:
            # Never seeded (a subclass whose __init__ did not call up).
            self._seed_from_os()
        mt = self._mt
        kk = 0
        while kk < _N - _M:
            y = (mt[kk] & _UPPER) | (mt[kk + 1] & _LOWER)
            mt[kk] = mt[kk + _M] ^ (y >> 1) ^ (_MATRIX_A if y & 1 else 0)
            kk += 1
        while kk < _N - 1:
            y = (mt[kk] & _UPPER) | (mt[kk + 1] & _LOWER)
            mt[kk] = mt[kk + (_M - _N)] ^ (y >> 1) ^ (_MATRIX_A if y & 1 else 0)
            kk += 1
        y = (mt[_N - 1] & _UPPER) | (mt[0] & _LOWER)
        mt[_N - 1] = mt[_M - 1] ^ (y >> 1) ^ (_MATRIX_A if y & 1 else 0)
        self._index = 0

    def random(self):
        """random() -> x in the interval [0, 1)."""
        a = self._next32() >> 5
        b = self._next32() >> 6
        return (a * 67108864.0 + b) * (1.0 / 9007199254740992.0)

    def getrandbits(self, k):
        """getrandbits(k) -> x.  Generates an int with k random bits."""
        if not isinstance(k, int):
            raise TypeError("'%s' object cannot be interpreted as an integer" % type(k).__name__)
        if k < 0:
            raise ValueError("Cannot convert negative int")
        if k == 0:
            return 0
        if k <= 32:
            return self._next32() >> (32 - k)
        result = 0
        shift = 0
        while k > 0:
            r = self._next32()
            if k < 32:
                r >>= 32 - k
            result |= r << shift
            shift += 32
            k -= 32
        return result

    def getstate(self):
        """getstate() -> tuple containing the current state."""
        return tuple(self._mt) + (self._index,)

    def setstate(self, state):
        """setstate(state) -> None.  Restores generator state."""
        if len(state) != _N + 1:
            raise ValueError("state vector is the wrong size")
        new = [0] * _N
        i = 0
        while i < _N:
            v = state[i]
            if not isinstance(v, int):
                raise TypeError("state vector items must be integers")
            new[i] = v & _MASK
            i += 1
        index = state[_N]
        if not isinstance(index, int):
            raise TypeError("state vector items must be integers")
        if index < 0 or index > _N:
            raise ValueError("invalid state")
        self._mt = new
        self._index = index
