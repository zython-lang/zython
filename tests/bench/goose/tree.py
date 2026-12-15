# goose bench "tree" (bench/cpp/tree.cpp, variant 0): build a complete binary
# tree of the given depth (one object per node), sum it eight times.
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


class TNode:
    __slots__ = ("v", "l", "r")

    def __init__(self, v):
        self.v = v
        self.l = None
        self.r = None


def build(depth, seed):
    n = TNode(seed % 1000)
    if depth:
        n.l = build(depth - 1, xs_next(seed))
        n.r = build(depth - 1, xs_next((seed + 1) & M))
    return n


def sum_tree(n, p):
    s = n.v ^ p
    if n.l is not None:
        s += sum_tree(n.l, p)
    if n.r is not None:
        s += sum_tree(n.r, p)
    return s


def main(depth):
    root = build(depth, 12345)
    total = 0
    for p in range(8):
        total += sum_tree(root, p)
    print((1 << (depth + 1)) - 1)
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 16)
