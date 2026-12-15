import decimal
from decimal import Decimal, getcontext, localcontext, ROUND_HALF_UP, ROUND_DOWN, InvalidOperation, DivisionByZero

print(Decimal("1.1") + Decimal("2.2"), Decimal("10") / Decimal("4"), Decimal("1.10") * 3, -Decimal("0.5"))
print(Decimal(1) / Decimal(3), Decimal("2").sqrt(), Decimal("1e3"), Decimal("1E+2").normalize(), Decimal("100").normalize())
print(Decimal("3.14159").quantize(Decimal("0.01")), Decimal("2.675").quantize(Decimal("0.01"), rounding=ROUND_HALF_UP), Decimal("-2.9").to_integral_value(rounding=ROUND_DOWN))
with localcontext() as ctx:
    ctx.prec = 5
    print(Decimal(1) / Decimal(7), ctx.prec)
print(getcontext().prec, Decimal("1.5") == Decimal("1.50"), Decimal("1.5") < 2, Decimal("NaN").is_nan(), Decimal("-0").is_signed())
print(Decimal(0.1) == Decimal("0.1"), str(Decimal("0.1")), Decimal("12.345").as_tuple(), Decimal("7") % 4, Decimal("7") // 2)
try:
    Decimal("abc")
except InvalidOperation:
    print("InvalidOperation")
try:
    Decimal(1) / 0
except DivisionByZero:
    print("DivisionByZero")
print(Decimal("1.23456789").ln() > 0, max(Decimal(2), Decimal(3)), round(Decimal("2.5")), int(Decimal("9.99")), float(Decimal("0.25")))
