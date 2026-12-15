def collatz(n: int) -> int:
    steps = 0
    while n != 1:
        n = n // 2 if n % 2 == 0 else 3 * n + 1
        steps += 1
    return steps


print(max(range(1, 100_000), key=collatz))
print(collatz(27), min(range(2, 50), key=collatz))
