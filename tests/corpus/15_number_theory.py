"""Number theory with Python's arbitrary-precision integers: a segmented
sieve, Miller-Rabin, Pollard's rho, a toy RSA round trip, continued
fractions with fractions.Fraction, pi to many digits with a spigot and with
decimal, big factorials and Fibonacci by matrix powers.
"""
import math
from decimal import Decimal, getcontext
from fractions import Fraction
from functools import reduce


def sieve(limit):
    flags = bytearray([1]) * (limit + 1)
    flags[0:2] = b"\x00\x00"
    for p in range(2, math.isqrt(limit) + 1):
        if flags[p]:
            flags[p * p::p] = bytes(len(range(p * p, limit + 1, p)))
    return [i for i, f in enumerate(flags) if f]


def is_probable_prime(n):
    if n < 2:
        return False
    small = [2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37]
    for p in small:
        if n % p == 0:
            return n == p
    d, s = n - 1, 0
    while d % 2 == 0:
        d //= 2
        s += 1
    for a in small:
        x = pow(a, d, n)
        if x in (1, n - 1):
            continue
        for _ in range(s - 1):
            x = x * x % n
            if x == n - 1:
                break
        else:
            return False
    return True


def pollard_rho(n):
    if n % 2 == 0:
        return 2
    for c in range(1, 50):
        x = y = 2
        d = 1
        while d == 1:
            x = (x * x + c) % n
            y = (y * y + c) % n
            y = (y * y + c) % n
            d = math.gcd(abs(x - y), n)
        if d != n:
            return d
    return n


def factorize(n):
    if n == 1:
        return []
    if is_probable_prime(n):
        return [n]
    d = pollard_rho(n)
    return sorted(factorize(d) + factorize(n // d))


def next_prime(n):
    n += 1 + (n % 2 == 1)
    while not is_probable_prime(n):
        n += 2
    return n


def rsa_demo():
    p = next_prime(2 ** 127)
    q = next_prime(3 ** 80)
    n = p * q
    phi = (p - 1) * (q - 1)
    e = 65537
    d = pow(e, -1, phi)
    message = int.from_bytes("Zython says hi".encode(), "big")
    cipher = pow(message, e, n)
    plain = pow(cipher, d, n)
    text = plain.to_bytes((plain.bit_length() + 7) // 8, "big").decode()
    return n.bit_length(), hex(cipher)[:20], text


def continued_fraction(x, terms):
    out = []
    for _ in range(terms):
        a = math.floor(x)
        out.append(a)
        x -= a
        if x == 0:
            break
        x = 1 / x
    return out


def convergents(cf):
    result = []
    for k in range(1, len(cf) + 1):
        f = Fraction(cf[k - 1])
        for a in reversed(cf[:k - 1]):
            f = a + 1 / f
        result.append(f)
    return result


def pi_spigot(digits):
    q, r, t, k, n, l = 1, 0, 1, 1, 3, 3
    out = []
    while len(out) < digits:
        if 4 * q + r - t < n * t:
            out.append(n)
            q, r, n = 10 * q, 10 * (r - n * t), (10 * (3 * q + r)) // t - 10 * n
        else:
            q, r, t, k, n, l = q * k, (2 * q + r) * l, t * l, k + 1, (q * (7 * k + 2) + r * l) // (t * l), l + 2
    return "".join(map(str, out))


def pi_decimal(digits):
    getcontext().prec = digits + 5
    # Machin: pi = 16 atan(1/5) - 4 atan(1/239).
    def atan_inv(x):
        x = Decimal(x)
        total = term = 1 / x
        x2 = x * x
        k = 1
        while True:
            term /= -x2
            k += 2
            step = term / k
            if abs(step) < Decimal(10) ** -(digits + 3):
                break
            total += step
        return total

    pi = 16 * atan_inv(5) - 4 * atan_inv(239)
    return str(pi)[:digits + 1]


def fib_matrix(n):
    def mul(a, b):
        return [[a[0][0] * b[0][0] + a[0][1] * b[1][0], a[0][0] * b[0][1] + a[0][1] * b[1][1]],
                [a[1][0] * b[0][0] + a[1][1] * b[1][0], a[1][0] * b[0][1] + a[1][1] * b[1][1]]]

    result = [[1, 0], [0, 1]]
    base = [[1, 1], [1, 0]]
    while n:
        if n & 1:
            result = mul(result, base)
        base = mul(base, base)
        n >>= 1
    return result[0][1]


def main():
    primes = sieve(100000)
    print("primes below 100000:", len(primes), "last:", primes[-3:])
    twins = sum(1 for a, b in zip(primes, primes[1:]) if b - a == 2)
    print("twin pairs:", twins, "largest gap:", max(b - a for a, b in zip(primes, primes[1:])))
    for n in [2 ** 61 - 1, 2 ** 67 - 1, 600851475143, 10 ** 18 + 9, 2 ** 64 + 1]:
        print(f"{n} -> {factorize(n)}")
    bits, cipher, text = rsa_demo()
    print(f"rsa: {bits}-bit modulus, cipher {cipher}..., decrypted {text!r}")
    cf = continued_fraction(Fraction(415, 93), 10)
    print("cf(415/93) =", cf, "back:", convergents(cf)[-1])
    sqrt2 = convergents([1] + [2] * 9)
    print("sqrt(2) convergents:", [str(f) for f in sqrt2[-3:]], float(sqrt2[-1]))
    s1 = pi_spigot(60)
    s2 = pi_decimal(60).replace(".", "")
    print("pi:", s1[0] + "." + s1[1:], "agree:", s1 == s2[:60])
    f1000 = math.factorial(1000)
    print("1000! has", len(str(f1000)), "digits, digit sum", sum(map(int, str(f1000))),
          "trailing zeros", len(str(f1000)) - len(str(f1000).rstrip("0")))
    print("fib(500) =", fib_matrix(500))
    print("lcm(1..40) =", reduce(math.lcm, range(1, 41)))
    h = sum(Fraction(1, k) for k in range(1, 30))
    print("H(29) =", h.numerator % 10 ** 12, "/", h.denominator % 10 ** 12, float(h))
    print("2**1000 digits:", len(str(2 ** 1000)), (2 ** 1000) % 1000007, divmod(-7 ** 33, 10 ** 9 + 7))
    print("comb/perm:", math.comb(100, 50) % 10 ** 9, math.perm(20, 10), math.isqrt(10 ** 40 + 12345))


if __name__ == "__main__":
    main()
