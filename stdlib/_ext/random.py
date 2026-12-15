"""Parts of `random` written in Python (the rest is native).

`Random` is a generator with a state of its own: the module's native
functions (CPython's Mersenne Twister and algorithms, so a seed gives
CPython's numbers) are turned to the object's generator while a method
runs, so instances do not disturb each other or the module's functions,
and a class of the program can derive from it.
"""

from random import (getstate as _getstate, setstate as _setstate, seed as _seed,
                    random as _random, uniform as _uniform, randint as _randint,
                    randrange as _randrange, choice as _choice, shuffle as _shuffle,
                    sample as _sample, choices as _choices, gauss as _gauss,
                    lognormvariate as _lognormvariate, expovariate as _expovariate,
                    triangular as _triangular, getrandbits as _getrandbits,
                    normalvariate as _normalvariate,
                    _zy_gen_new, _zy_gen_swap)

from math import (log as _log, exp as _exp, pi as _pi, e as _e, sqrt as _sqrt,
                  acos as _acos, cos as _cos, floor as _floor, lgamma as _lgamma,
                  log2 as _log2, fabs as _fabs)

__all__ = ["Random", "SystemRandom", "betavariate", "gammavariate", "vonmisesvariate",
           "paretovariate", "weibullvariate", "binomialvariate", "randbytes"]

_LOG4 = _log(4.0)
_SG_MAGICCONST = 1.0 + _log(4.5)
_TWOPI = 2.0 * _pi


# CPython's algorithms (Lib/random.py), on the module's generator.

def gammavariate(alpha, beta):
    if alpha <= 0.0 or beta <= 0.0:
        raise ValueError('gammavariate: alpha and beta must be > 0.0')
    if alpha > 1.0:
        ainv = _sqrt(2.0 * alpha - 1.0)
        bbb = alpha - _LOG4
        ccc = alpha + ainv
        while True:
            u1 = _random()
            if not 1e-7 < u1 < 0.9999999:
                continue
            u2 = 1.0 - _random()
            v = _log(u1 / (1.0 - u1)) / ainv
            x = alpha * _exp(v)
            z = u1 * u1 * u2
            r = bbb + ccc * v - x
            if r + _SG_MAGICCONST - 4.5 * z >= 0.0 or r >= _log(z):
                return x * beta
    elif alpha == 1.0:
        return -_log(1.0 - _random()) * beta
    else:
        while True:
            u = _random()
            b = (_e + alpha) / _e
            p = b * u
            if p <= 1.0:
                x = p ** (1.0 / alpha)
            else:
                x = -_log((b - p) / alpha)
            u1 = _random()
            if p > 1.0:
                if u1 <= x ** (alpha - 1.0):
                    break
            elif u1 <= _exp(-x):
                break
        return x * beta


def betavariate(alpha, beta):
    y = gammavariate(alpha, 1.0)
    if y:
        return y / (y + gammavariate(beta, 1.0))
    return 0.0


def vonmisesvariate(mu, kappa):
    if kappa <= 1e-6:
        return _TWOPI * _random()
    s = 0.5 / kappa
    r = s + _sqrt(1.0 + s * s)
    while True:
        u1 = _random()
        z = _cos(_pi * u1)
        d = z / (r + z)
        u2 = _random()
        if u2 < 1.0 - d * d or u2 <= (1.0 - d) * _exp(d):
            break
    q = 1.0 / r
    f = (q + z) / (1.0 + q * z)
    u3 = _random()
    if u3 > 0.5:
        theta = (mu + _acos(f)) % _TWOPI
    else:
        theta = (mu - _acos(f)) % _TWOPI
    return theta


def paretovariate(alpha):
    u = 1.0 - _random()
    return u ** (-1.0 / alpha)


def weibullvariate(alpha, beta):
    u = 1.0 - _random()
    return alpha * (-_log(u)) ** (1.0 / beta)


def binomialvariate(n=1, p=0.5):
    if n < 0:
        raise ValueError("n must be non-negative")
    if p <= 0.0 or p >= 1.0:
        if p == 0.0:
            return 0
        if p == 1.0:
            return n
        raise ValueError("p must be in the range 0.0 <= p <= 1.0")
    if n == 1:
        return int(_random() < p)
    if p > 0.5:
        return n - binomialvariate(n, 1.0 - p)
    if n * p < 10.0:
        x = y = 0
        c = _log2(1.0 - p)
        if not c:
            return x
        while True:
            r = _random()
            if r == 0.0:
                continue
            y += _floor(_log2(r) / c) + 1
            if y > n:
                return x
            x += 1
    setup_complete = False
    spq = _sqrt(n * p * (1.0 - p))
    b = 1.15 + 2.53 * spq
    a = -0.0873 + 0.0248 * b + 0.01 * p
    c = n * p + 0.5
    vr = 0.92 - 4.2 / b
    alpha = lpq = 0.0
    m = 0
    h = 0.0
    while True:
        u = _random()
        u -= 0.5
        us = 0.5 - _fabs(u)
        if us == 0.0:
            continue
        k = _floor((2.0 * a / us + b) * u + c)
        if k < 0 or k > n:
            continue
        v = _random()
        if us >= 0.07 and v <= vr:
            return k
        if not setup_complete:
            alpha = (2.83 + 5.1 / b) * spq
            lpq = _log(p / (1.0 - p))
            m = _floor((n + 1) * p)
            h = _lgamma(m + 1) + _lgamma(n - m + 1)
            setup_complete = True
        v *= alpha / (a / (us * us) + b)
        if _log(v) <= h - _lgamma(k + 1) - _lgamma(n - k + 1) + (k - m) * lpq:
            return k


def randbytes(n):
    return _getrandbits(n * 8).to_bytes(n, "little")


_BIG_BOUND = 1 << 62

class Random:
    """Random number generator base class used by bound module functions."""

    VERSION = 3

    def __init__(self, x=None):
        self._h = _zy_gen_new()
        self.seed(x)

    # The module's functions draw from this object's own generator while
    # a method runs.
    def _enter(self):
        return _zy_gen_swap(self._h)

    def _leave(self, outer):
        _zy_gen_swap(outer)

    def seed(self, a=None, version=2):
        o = _zy_gen_swap(self._h)
        try:
            _seed(a, version)
        finally:
            _zy_gen_swap(o)

    def getstate(self):
        o = _zy_gen_swap(self._h)
        st = _getstate()
        _zy_gen_swap(o)
        return st

    def setstate(self, state):
        o = _zy_gen_swap(self._h)
        try:
            _setstate(state)
        finally:
            _zy_gen_swap(o)

    def random(self):
        o = self._enter()
        v = _random()
        self._leave(o)
        return v

    def uniform(self, a, b):
        o = self._enter()
        v = _uniform(a, b)
        self._leave(o)
        return v

    # Bounds beyond 62 bits: CPython's own way (`_randbelow` over
    # `getrandbits`), the same numbers from the same seed.
    def _randbelow_big(self, n):
        k = n.bit_length()
        r = self.getrandbits(k)
        while r >= n:
            r = self.getrandbits(k)
        return r

    def _randrange_big(self, start, stop, step):
        width = stop - start
        if step == 1:
            if width > 0:
                return start + self._randbelow_big(width)
            raise ValueError(f"empty range in randrange({start}, {stop})")
        if step > 0:
            n = (width + step - 1) // step
        elif step < 0:
            n = (width + step + 1) // step
        else:
            raise ValueError("zero step for randrange()")
        if n <= 0:
            raise ValueError(f"empty range in randrange({start}, {stop}, {step})")
        return start + step * self._randbelow_big(n)

    def randint(self, a, b):
        if a < -_BIG_BOUND or b >= _BIG_BOUND:
            return self._randrange_big(a, b + 1, 1)
        o = self._enter()
        v = _randint(a, b)
        self._leave(o)
        return v

    def randrange(self, start, stop=None, step=1):
        if stop is None:
            if start >= _BIG_BOUND:
                return self._randbelow_big(start)
        elif start < -_BIG_BOUND or start >= _BIG_BOUND or stop < -_BIG_BOUND or stop >= _BIG_BOUND or step >= _BIG_BOUND or step < -_BIG_BOUND:
            return self._randrange_big(start, stop, step)
        o = self._enter()
        try:
            if stop is None:
                v = _randrange(start)
            else:
                v = _randrange(start, stop, step)
        finally:
            self._leave(o)
        return v

    def choice(self, seq):
        o = self._enter()
        try:
            v = _choice(seq)
        finally:
            self._leave(o)
        return v

    def shuffle(self, x):
        o = self._enter()
        _shuffle(x)
        self._leave(o)

    def sample(self, population, k, *, counts=None):
        o = self._enter()
        try:
            if counts is None:
                v = _sample(population, k)
            else:
                v = _sample(population, k, counts=counts)
        finally:
            self._leave(o)
        return v

    def choices(self, population, weights=None, *, cum_weights=None, k=1):
        o = self._enter()
        try:
            v = _choices(population, weights, cum_weights=cum_weights, k=k)
        finally:
            self._leave(o)
        return v

    def gauss(self, mu=0.0, sigma=1.0):
        o = self._enter()
        v = _gauss(mu, sigma)
        self._leave(o)
        return v

    def normalvariate(self, mu=0.0, sigma=1.0):
        o = self._enter()
        v = _normalvariate(mu, sigma)
        self._leave(o)
        return v

    def lognormvariate(self, mu, sigma):
        o = self._enter()
        v = _lognormvariate(mu, sigma)
        self._leave(o)
        return v

    def expovariate(self, lambd=1.0):
        o = self._enter()
        v = _expovariate(lambd)
        self._leave(o)
        return v

    def triangular(self, low=0.0, high=1.0, mode=None):
        o = self._enter()
        v = _triangular(low, high, mode)
        self._leave(o)
        return v

    def getrandbits(self, k):
        if k < 0:
            raise ValueError("Cannot convert negative int")
        o = self._enter()
        try:
            v = _getrandbits(k)
        finally:
            self._leave(o)
        return v

    def randbytes(self, n):
        return self.getrandbits(n * 8).to_bytes(n, "little")

    def gammavariate(self, alpha, beta):
        o = self._enter()
        try:
            v = gammavariate(alpha, beta)
        finally:
            self._leave(o)
        return v

    def betavariate(self, alpha, beta):
        o = self._enter()
        try:
            v = betavariate(alpha, beta)
        finally:
            self._leave(o)
        return v

    def vonmisesvariate(self, mu, kappa):
        o = self._enter()
        v = vonmisesvariate(mu, kappa)
        self._leave(o)
        return v

    def paretovariate(self, alpha):
        o = self._enter()
        v = paretovariate(alpha)
        self._leave(o)
        return v

    def weibullvariate(self, alpha, beta):
        o = self._enter()
        v = weibullvariate(alpha, beta)
        self._leave(o)
        return v

    def binomialvariate(self, n=1, p=0.5):
        o = self._enter()
        try:
            v = binomialvariate(n, p)
        finally:
            self._leave(o)
        return v


class SystemRandom(Random):
    """Random numbers from the system's entropy: reseeded on every draw,
    with no state to save."""

    def _enter(self):
        outer = _zy_gen_swap(self._h)
        _seed(None)
        return outer

    def seed(self, *args, **kwds):
        return None

    def getstate(self, *args, **kwds):
        raise NotImplementedError("System entropy source does not have state.")

    def setstate(self, *args, **kwds):
        raise NotImplementedError("System entropy source does not have state.")
