# goose bench "interp" (bench/cpp/interp.cpp, variant 0): build an expression
# tree of the given depth (a class per node kind), evaluate it eight times.
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x

MOD = 1000003


class Num:
    def __init__(self, v):
        self.v = v

    def eval(self, p):
        return (self.v + p) % MOD


class Add:
    def __init__(self, l, r):
        self.l = l
        self.r = r

    def eval(self, p):
        return (self.l.eval(p) + self.r.eval(p)) % MOD


class Mul:
    def __init__(self, l, r):
        self.l = l
        self.r = r

    def eval(self, p):
        return (self.l.eval(p) * self.r.eval(p)) % MOD


class Neg:
    def __init__(self, of):
        self.of = of

    def eval(self, p):
        return (MOD - self.of.eval(p)) % MOD


count = 0


def build(depth, seed):
    global count
    s = xs_next(seed)
    count += 1
    if depth == 0:
        return Num(s % 1000)
    k = s % 8
    if k < 1:
        return Neg(build(depth - 1, s))
    a = build(depth - 1, s)
    b = build(depth - 1, xs_next(s))
    if k < 5:
        return Add(a, b)
    return Mul(a, b)


def main(depth):
    root = build(depth, 12345)
    total = 0
    for p in range(8):
        total = (total + root.eval(p)) % MOD
    print(count)
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 16)
