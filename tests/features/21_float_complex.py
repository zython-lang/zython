# float, complex, cmath
import cmath, math
print(0.1 + 0.2, 1 / 3, 1e100, 1e-7, 2.5e15, 1.0, -0.0)
print(float("inf"), float("-inf"), float("nan") != float("nan"))
print(round(2.5), round(3.5), round(2.675, 2), int(-2.7), 7 // 2.0, -7 % 3.0)
print(math.floor(-1.5), math.ceil(1.2), math.sqrt(2), math.pi)
print((0.1).hex(), float.fromhex("0x1.8p1"), (2.5).as_integer_ratio())
z = 3 + 4j
print(z, abs(z), z.conjugate(), z * z, z / (1 - 1j), z ** 2)
print(z.real, z.imag, complex(1, 2), complex("1+2j"))
print(cmath.sqrt(-1), cmath.exp(1j * math.pi), cmath.phase(-1))
print(cmath.polar(1j), cmath.rect(2, 0))
print(1j ** 2, (1 + 1j) == complex(1, 1), repr(1.5 - 2j))
print(5e-324, 1.7976931348623157e308, 123456789.123456789)
