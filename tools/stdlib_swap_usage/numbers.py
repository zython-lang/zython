import numbers
from numbers import Number, Complex, Real, Rational, Integral
from fractions import Fraction
from decimal import Decimal

for v in (1, 2.5, 3 + 4j, Fraction(1, 2), True, Decimal("1.5"), "s"):
    print(type(v).__name__, isinstance(v, Number), isinstance(v, Complex), isinstance(v, Real), isinstance(v, Rational), isinstance(v, Integral))
print(issubclass(Integral, Rational), issubclass(Rational, Real), issubclass(Real, Complex), issubclass(Complex, Number))
print(Fraction(3, 4).numerator, Fraction(3, 4).denominator, (5).numerator, (5).denominator, (2.5).real, (3 + 4j).imag)
