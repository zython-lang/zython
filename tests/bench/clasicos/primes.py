def sieve(n):
    is_p = [True] * (n + 1)
    is_p[0] = False
    is_p[1] = False
    i = 2
    while i * i <= n:
        if is_p[i]:
            for j in range(i * i, n + 1, i):
                is_p[j] = False
        i += 1
    count = 0
    for k in range(n + 1):
        if is_p[k]:
            count += 1
    return count


def main():
    total = 0
    for _ in range(10):
        total += sieve(10_000_000)
    print(total)


main()
