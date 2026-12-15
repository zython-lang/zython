import _pydecimal
from _pydecimal import Decimal, getcontext, Context, ROUND_HALF_EVEN

print(Decimal("1.1") + Decimal("2.2"), Decimal(1) / Decimal(3), Decimal("2").sqrt(), Decimal("3.14159").quantize(Decimal("0.01")))
c = Context(prec=4, rounding=ROUND_HALF_EVEN)
print(c.divide(Decimal(1), Decimal(7)), c.power(Decimal(2), Decimal(10)), Decimal("1e5").to_integral(), Decimal("0.5").is_zero())
print(getcontext().prec, Decimal("12.50").normalize(), Decimal("-1.5").copy_abs(), Decimal(10).ln().quantize(Decimal("0.0001")))
