# La criba de ../sieve.py, con tipos: una lista de Bool, el tachado con
# paso `i` (Mojo no tiene asignación a rebanadas) y la lista de primos.
from std.math import sqrt


def primes_below(n: Int) -> List[Int]:
    var sieve = List[Bool](length=n, fill=True)
    sieve[0] = False
    sieve[1] = False
    for i in range(2, Int(sqrt(Float64(n))) + 1):
        if sieve[i]:
            for j in range(i * i, n, i):
                sieve[j] = False
    var primes = List[Int]()
    for i in range(n):
        if sieve[i]:
            primes.append(i)
    return primes^


def main():
    print(len(primes_below(100_000_000)))
