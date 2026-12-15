# arbitrary precision int
print(2 ** 200)
print(3 ** 100 * 7 ** 50 - 1)
print(10 ** 30 // 7, 10 ** 30 % 7, divmod(-10 ** 30, 7))
print(-(2 ** 100) >> 3, (1 << 150) | 5, (2 ** 80) & (2 ** 80 - 1), 2 ** 70 ^ 1)
f = 1
for i in range(1, 40):
    f *= i
print(f)
print(int("123456789012345678901234567890") + 1)
print(hex(2 ** 100), bin(2 ** 70), oct(8 ** 30))
print(pow(3, 10 ** 20, 10 ** 9 + 7), pow(7, -1, 13))
print((2 ** 100).bit_length(), (2 ** 64).to_bytes(9, "big"))
print(int.from_bytes(b"\xff" * 12, "little"))
print(float(2 ** 100), 2 ** 100 == 2.0 ** 100, 10 ** 20 > 1e19)
import math
print(math.gcd(2 ** 100, 6 ** 50), math.isqrt(10 ** 40), math.factorial(30))
print(str(-2 ** 99), abs(-(10 ** 25)), hash(2 ** 61 - 1), hash(2 ** 100))
