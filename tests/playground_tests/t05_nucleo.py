def fib(n: int) -> int:
    if n < 2:
        return n
    return fib(n - 1) + fib(n - 2)


def media(xs: list[float]) -> float:
    return sum(xs) / len(xs)


print(fib(20), [fib(i) for i in range(10)])
xs = [3.5, 1.25, 8.0, -2.0]
print(media(xs), max(xs), min(xs), abs(-7), abs(-2.5))
print(f"{media(xs):.3f} | {42:>6} | {255:x} | {1234567:,} | {0.5:.1%}")
print(7 // 2, -7 // 2, 7 % 3, -7 % 3, 2 ** 10, 7 / 2, 1e20, 1.5e-7, 0.1 + 0.2)
nombres = ["ana", "Luis", "eva"]
nombres.append("bob")
nombres.sort()
print(nombres, len(nombres), "eva" in nombres, "zoe" not in nombres)
print(", ".join(nombres), "abc".upper(), "XyZ".lower(), "ab" * 3)
n = 0
while True:
    n += 1
    if n % 2 == 0:
        continue
    if n > 9:
        break
print(n, 1 < n < 20, not n, int("12") + int(3.9), float("2.5") * 2)
evens = [x * x for x in range(20) if x % 2 == 0]
print(evens[1:4], evens[::-2], evens[-1], any(x > 300 for x in evens), all(x >= 0 for x in evens))
for i, w in enumerate(["a", "b"]):
    print(i, w)
for a, b in zip([1, 2, 3], ["x", "y"]):
    print(a, b, end=";")
print()
print(sorted([5, 2, 9], reverse=True), str(3.0), str(10), bool(0), [True, False])
s = "héllo"
print(len(s), s[1], [c for c in "abc"])
