from fractions import Fraction
import math
a, b = Fraction(3, 4), Fraction(5, 6)
print(a + b, a - b, a * b, a / b, a // b, a % b, a ** 2, a ** -2, -a, abs(-a))
print(Fraction("3/7"), Fraction("0.125"), Fraction(1.5), Fraction(" -2/4 "), Fraction("1e-3"), Fraction(7))
print(Fraction(0.1).limit_denominator(100), Fraction(math.pi).limit_denominator(1000))
print(a < b, a == Fraction(6, 8), a > 0.5, a == 0.75, hash(Fraction(1, 2)) == hash(0.5))
print(round(Fraction(7, 2)), round(Fraction(5, 2)), round(Fraction(22, 7), 2), math.floor(Fraction(-7, 2)), math.ceil(Fraction(7, 2)), int(Fraction(-7, 2)))
print(float(Fraction(1, 3)), Fraction(1, 3).as_integer_ratio(), (1.25).as_integer_ratio())
print(a.numerator, a.denominator, repr(a), str(Fraction(5)), format(Fraction(1, 3), ".4f"))
print(sum([Fraction(1, n) for n in range(1, 8)]), Fraction(1, 2) + 1, 2 * Fraction(1, 3), 1 / Fraction(3))
print(Fraction.from_float(0.5), Fraction.from_decimal(__import__("decimal").Decimal("0.75")))
print(Fraction(3, 4).is_integer(), Fraction(4, 2).is_integer(), Fraction(-3, 6))
print(divmod(Fraction(7, 2), Fraction(1, 3)), pow(Fraction(2, 3), 3), Fraction(2, 3) ** Fraction(2))
try:
    Fraction(1, 0)
except ZeroDivisionError as e:
    print("ZeroDivisionError", e)
try:
    Fraction("abc")
except ValueError as e:
    print("ValueError", e)
print(f"{Fraction(22, 7):.3f} {Fraction(1, 3):>8} {Fraction(-1, 3):+}", bool(Fraction(0)))
