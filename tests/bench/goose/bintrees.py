# goose bench "bintrees" (bench/cpp/bintrees.cpp, variant 0): the classic
# binary-trees: a stretch tree, many short-lived trees of growing depth and
# one long-lived tree, one object per node.
import sys

MINDEPTH = 4


class Node:
    __slots__ = ("l", "r")

    def __init__(self, l, r):
        self.l = l
        self.r = r


def make(depth):
    if depth == 0:
        return Node(None, None)
    return Node(make(depth - 1), make(depth - 1))


def check(n):
    if n.l is None or n.r is None:
        return 1
    return 1 + check(n.l) + check(n.r)


def main(maxdepth):
    print(check(make(maxdepth + 1)))
    lroot = make(maxdepth)
    for d in range(MINDEPTH, maxdepth + 1, 2):
        iters = 1 << (maxdepth - d + MINDEPTH)
        total = 0
        for _ in range(iters):
            total += check(make(d))
        print(iters)
        print(d)
        print(total)
    print(check(lroot))


main(int(sys.argv[1]) if len(sys.argv) > 1 else 15)
