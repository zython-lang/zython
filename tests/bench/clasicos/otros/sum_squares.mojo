# La suma de cuadrados de ../sum_squares.py: el resultado (~3,3·10²⁶) no
# cabe en 64 bits, así que se acumula en 128.


def main():
    var s: UInt128 = 0
    for x in range(1_000_000_000):
        s += UInt128(x) * UInt128(x)
    print(s)
