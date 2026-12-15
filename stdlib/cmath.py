"""cmath: complex numbers (the `complex` type) and math functions over them."""

import math

pi = math.pi
e = math.e
tau = math.tau
inf = math.inf
nan = math.nan


def _part(x):
    s = repr(float(x))
    if s.endswith(".0"):
        return s[:-2]
    return s


class complex:
    """A complex number `real + imag*j`."""

    def __init__(self, real=0.0, imag=0.0):
        re = 0.0
        im = 0.0
        if isinstance(real, str):
            z = _parse(real)
            re = z.real
            im = z.imag
        elif isinstance(real, complex):
            re = real.real
            im = real.imag + float(imag)
        else:
            re = float(real)
            im = float(imag)
        self.real: float = re
        self.imag: float = im

    def conjugate(self):
        return complex(self.real, -self.imag)

    def __repr__(self):
        if self.real == 0.0 and math.copysign(1.0, self.real) > 0:
            return _part(self.imag) + "j"
        im = _part(self.imag)
        if not (im.startswith("-") or im == "nan"):
            im = "+" + im
        return "(" + _part(self.real) + im + "j)"

    def __str__(self):
        return self.__repr__()

    def __format__(self, spec):
        if spec == "":
            return self.__repr__()
        im = format(self.imag, spec)
        if not im.startswith("-"):
            im = "+" + im
        return format(self.real, spec) + im + "j"

    def __hash__(self):
        if self.imag == 0.0:
            return hash(self.real)
        return hash((self.real, self.imag))

    def __bool__(self):
        return self.real != 0.0 or self.imag != 0.0

    def __eq__(self, other):
        if isinstance(other, complex):
            return self.real == other.real and self.imag == other.imag
        if isinstance(other, (int, float, bool)):
            return self.imag == 0.0 and self.real == other
        return NotImplemented

    def __ne__(self, other):
        return not self.__eq__(other)

    def __neg__(self):
        return complex(-self.real, -self.imag)

    def __pos__(self):
        return complex(self.real, self.imag)

    def __abs__(self):
        return math.hypot(self.real, self.imag)

    def __add__(self, other):
        if isinstance(other, complex):
            return complex(self.real + other.real, self.imag + other.imag)
        return complex(self.real + float(other), self.imag)

    def __radd__(self, other):
        return complex(float(other) + self.real, self.imag)

    def __sub__(self, other):
        if isinstance(other, complex):
            return complex(self.real - other.real, self.imag - other.imag)
        return complex(self.real - float(other), self.imag)

    def __rsub__(self, other):
        return complex(float(other) - self.real, -self.imag)

    def __mul__(self, other):
        if isinstance(other, complex):
            return complex(self.real * other.real - self.imag * other.imag,
                           self.real * other.imag + self.imag * other.real)
        return complex(self.real * float(other), self.imag * float(other))

    def __rmul__(self, other):
        return complex(float(other) * self.real, float(other) * self.imag)

    def __truediv__(self, other):
        if isinstance(other, complex):
            return _div(self.real, self.imag, other.real, other.imag)
        return _div(self.real, self.imag, float(other), 0.0)

    def __rtruediv__(self, other):
        return _div(float(other), 0.0, self.real, self.imag)

    def __pow__(self, other):
        if isinstance(other, complex):
            return _pow(self, other)
        if isinstance(other, int) and other >= 0 and other <= 100:
            r = complex(1.0, 0.0)
            b = complex(self.real, self.imag)
            n = other
            while n > 0:
                if n % 2 == 1:
                    r = r * b
                b = b * b
                n = n // 2
            return r
        return _pow(self, complex(float(other), 0.0))

    def __rpow__(self, other):
        return _pow(complex(float(other), 0.0), self)


def _div(a, b, c, d):
    if c == 0.0 and d == 0.0:
        raise ZeroDivisionError("complex division by zero")
    if abs(c) >= abs(d):
        r = d / c
        den = c + d * r
        return complex((a + b * r) / den, (b - a * r) / den)
    r = c / d
    den = c * r + d
    return complex((a * r + b) / den, (b * r - a) / den)


def _pow(z, w):
    if w.real == 0.0 and w.imag == 0.0:
        return complex(1.0, 0.0)
    if z.real == 0.0 and z.imag == 0.0:
        if w.imag != 0.0 or w.real < 0.0:
            raise ZeroDivisionError("zero to a negative or complex power")
        return complex(0.0, 0.0)
    r = abs(z)
    th = math.atan2(z.imag, z.real)
    lr = math.log(r)
    mag = math.exp(w.real * lr - w.imag * th)
    ang = w.imag * lr + w.real * th
    return complex(mag * math.cos(ang), mag * math.sin(ang))


def _parse(s):
    t = s.strip()
    if t.startswith("(") and t.endswith(")"):
        t = t[1:-1].strip()
    if t == "":
        raise ValueError("complex() arg is a malformed string")
    if not (t.endswith("j") or t.endswith("J")):
        return complex(float(t), 0.0)
    body = t[:-1]
    # The split point: the last sign that is not part of an exponent.
    k = len(body) - 1
    while k > 0:
        ch = body[k]
        if (ch == "+" or ch == "-") and body[k - 1] != "e" and body[k - 1] != "E":
            break
        k -= 1
    if k <= 0:
        if body == "" or body == "+":
            return complex(0.0, 1.0)
        if body == "-":
            return complex(0.0, -1.0)
        return complex(0.0, float(body))
    re_s = body[:k]
    im_s = body[k:]
    if im_s == "+":
        im = 1.0
    elif im_s == "-":
        im = -1.0
    else:
        im = float(im_s)
    return complex(float(re_s), im)


def _c(x):
    if isinstance(x, complex):
        return x
    return complex(float(x), 0.0)


def phase(z):
    """The argument of `z`, in radians (-pi, pi]."""
    w = _c(z)
    return math.atan2(w.imag, w.real)


def polar(z):
    """`(abs(z), phase(z))`."""
    w = _c(z)
    return (abs(w), math.atan2(w.imag, w.real))


def rect(r, phi):
    """The complex number with modulus `r` and argument `phi`."""
    return complex(r * math.cos(phi), r * math.sin(phi))


def exp(z):
    w = _c(z)
    m = math.exp(w.real)
    return complex(m * math.cos(w.imag), m * math.sin(w.imag))


def log(z, base=None):
    w = _c(z)
    if w.real == 0.0 and w.imag == 0.0:
        raise ValueError("math domain error")
    r = complex(math.log(abs(w)), math.atan2(w.imag, w.real))
    if base is None:
        return r
    return r / log(base)


def log10(z):
    return log(z) / complex(math.log(10.0), 0.0)


def sqrt(z):
    w = _c(z)
    if w.real == 0.0 and w.imag == 0.0:
        return complex(0.0, w.imag)
    r = abs(w)
    a = math.sqrt((r + abs(w.real)) / 2.0)
    if w.real >= 0.0:
        return complex(a, w.imag / (2.0 * a))
    return complex(abs(w.imag) / (2.0 * a), math.copysign(a, w.imag))


def sin(z):
    w = _c(z)
    return complex(math.sin(w.real) * math.cosh(w.imag), math.cos(w.real) * math.sinh(w.imag))


def cos(z):
    w = _c(z)
    return complex(math.cos(w.real) * math.cosh(w.imag), -math.sin(w.real) * math.sinh(w.imag))


def tan(z):
    return sin(z) / cos(z)


def sinh(z):
    w = _c(z)
    return complex(math.sinh(w.real) * math.cos(w.imag), math.cosh(w.real) * math.sin(w.imag))


def cosh(z):
    w = _c(z)
    return complex(math.cosh(w.real) * math.cos(w.imag), math.sinh(w.real) * math.sin(w.imag))


def tanh(z):
    return sinh(z) / cosh(z)


def asin(z):
    # -i * log(i*z + sqrt(1 - z*z))
    w = _c(z)
    iz = complex(-w.imag, w.real)
    r = log(iz + sqrt(complex(1.0, 0.0) - w * w))
    return complex(r.imag, -r.real)


def acos(z):
    a = asin(z)
    return complex(pi / 2 - a.real, -a.imag)


def atan(z):
    # i/2 * (log(1 - i*z) - log(1 + i*z))
    w = _c(z)
    iz = complex(-w.imag, w.real)
    d = log(complex(1.0, 0.0) - iz) - log(complex(1.0, 0.0) + iz)
    return complex(-d.imag / 2.0, d.real / 2.0)


def asinh(z):
    w = _c(z)
    return log(w + sqrt(w * w + complex(1.0, 0.0)))


def acosh(z):
    w = _c(z)
    return log(w + sqrt(w + complex(1.0, 0.0)) * sqrt(w - complex(1.0, 0.0)))


def atanh(z):
    w = _c(z)
    return (log(complex(1.0, 0.0) + w) - log(complex(1.0, 0.0) - w)) / complex(2.0, 0.0)


def isfinite(z):
    w = _c(z)
    return math.isfinite(w.real) and math.isfinite(w.imag)


def isinf(z):
    w = _c(z)
    return math.isinf(w.real) or math.isinf(w.imag)


def isnan(z):
    w = _c(z)
    return math.isnan(w.real) or math.isnan(w.imag)


def isclose(a, b, *, rel_tol=1e-09, abs_tol=0.0):
    x = _c(a)
    y = _c(b)
    if x == y:
        return True
    d = abs(x - y)
    return d <= rel_tol * abs(x) or d <= rel_tol * abs(y) or d <= abs_tol


infj = complex(0.0, math.inf)
nanj = complex(0.0, math.nan)
