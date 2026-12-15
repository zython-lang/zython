# goose bench "push" (bench/cpp/push.cpp, variant 0): push N records while
# keeping the index of every 64th one.
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


class Item:
    __slots__ = ("key", "val")

    def __init__(self, key, val):
        self.key = key
        self.val = val


def main(n):
    r = 12345
    items = []
    marks = []
    for i in range(n):
        r = xs_next(r)
        items.append(Item(r % 1000000, i % 97))
        if i % 64 == 0:
            marks.append(len(items) - 1)
    total = 0
    for it in items:
        total += it.key
    mt = 0
    for m in marks:
        mt += items[m].val
    print(len(items))
    print(len(marks))
    print(total)
    print(mt)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 1000000)
