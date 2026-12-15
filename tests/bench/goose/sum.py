# goose bench "sum" (bench/cpp/sum.cpp, variant 0): build a flat array of N
# small ints, then scan it eight times. Same xorshift64 input as goose.
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


def main(n):
    data = []
    r = 12345
    for _ in range(n):
        r = xs_next(r)
        data.append(r % 1000)
    total = 0
    for p in range(8):
        for x in data:
            total += x ^ p
    print(len(data))
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 1000000)
