# decimal: construction, arithmetic, rounding, formatting, contexts and signals
from decimal import *
import decimal

print(Decimal("1.1") + Decimal("2.2"), Decimal(1) / Decimal(7), Decimal(0.1))
print(Decimal((1, (3, 1, 4), -2)), Decimal(" -12.50e3 "), Decimal("NaN"), Decimal("-Infinity"), Decimal("sNaN12"))
a, b = Decimal("7.25"), Decimal("-2")
print(a + b, a - b, a * b, a / b, a // b, a % b, a ** 3, b ** -2, a.__divmod__(b))
print(1 + a, 10 - a, 3 * a, 1 / a, 20 // a, 20 % a, 2 ** Decimal(10), -a, +a, abs(b))
print(round(a), round(a, 1), round(Decimal("2.5")), int(a), float(a), bool(Decimal(0)), a > 7, a == 7.25, a < 8, 5 < a)
print(hash(Decimal(3)) == hash(3), hash(Decimal("1.5")), a.adjusted(), a.as_tuple(), Decimal("-0").is_signed())
print(a.quantize(Decimal("0.1")), a.quantize(Decimal("1"), rounding=ROUND_UP), a.to_integral_value(), Decimal("2").sqrt(), Decimal("1.2300").normalize())
print(a.max(b), a.min(b), a.compare(b), a.copy_abs(), a.copy_negate(), a.copy_sign(b), Decimal("NaN").is_nan(), Decimal("Inf").is_infinite())
for spec in ["f", ".2f", "10.3f", "<10.1f", "^12,.2f", "+.3e", "e", ".0e", "g", ".3g", "%", ".1%", "010.2f", "_>12", ",.0f"]:
    print(spec, format(Decimal("12345.6789"), spec), format(Decimal("-0.000123"), spec))
try:
    Decimal(1) / 0
except DivisionByZero as e:
    print("1/0", type(e).__name__, e)
try:
    Decimal(0) / Decimal(0)
except InvalidOperation as e:
    print("0/0", type(e).__name__, e)
try:
    Decimal("abc")
except ArithmeticError as e:
    print("bad", type(e).__name__, e)
try:
    Decimal("9e999999") * 10
except Overflow as e:
    print("big", type(e).__name__, e)
try:
    Decimal(5) % 0
except DecimalException as e:
    print("mod", type(e).__name__, e)
try:
    Decimal("1.5") + 1.5
except TypeError as e:
    print("float", type(e).__name__, e)
with localcontext() as c:
    c.prec = 5
    print(Decimal(1) / 3, Decimal(2).sqrt(), Decimal("123456789") + 0, getcontext().prec)
    c.rounding = ROUND_DOWN
    print(Decimal(2) / 3)
    c.traps[DivisionByZero] = False
    print(Decimal(1) / 0, c.flags[DivisionByZero])
with localcontext(prec=3, traps=[Inexact, Rounded]):
    try:
        Decimal(1) / 3
    except Inexact as e:
        print("inexact", type(e).__name__, e)
ctx = Context(prec=4, rounding=ROUND_HALF_UP, Emin=-9, Emax=9, traps=[Overflow, Clamped])
print(ctx, ctx.divide(Decimal(1), Decimal(3)), ctx.flags[Inexact])
try:
    ctx.multiply(Decimal("5e9"), Decimal(10))
except Overflow as e:
    print("ovf", type(e).__name__, e)
print(ExtendedContext.prec, BasicContext.rounding, DefaultContext.traps[InvalidOperation], getcontext().prec)
try:
    Decimal(3) // 0
except ArithmeticError as e:
    print("zde", e)
print(issubclass(InvalidOperation, ArithmeticError), issubclass(Overflow, Inexact), Overflow.__mro__[1].__name__)
tot = Decimal(0)
for _ in range(10):
    tot += Decimal("0.1")
print(tot, Decimal(10) ** 30, Decimal(2) ** 100, Decimal(2) ** -3, Decimal("1e-7"), Decimal("1E+7"))
