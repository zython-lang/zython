import cmath

z = complex(3, 4)
print(cmath.phase(z), abs(z), cmath.polar(z))
print(cmath.sqrt(-4), cmath.exp(1j * cmath.pi))
print(cmath.isclose(1 + 1j, 1 + 1.0000000001j), cmath.isnan(complex(float("nan"), 0)))
print(cmath.rect(2, 0), cmath.log10(100), round(cmath.sin(1 + 1j).real, 6))
