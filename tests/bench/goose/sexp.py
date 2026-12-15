# goose bench "sexp" (bench/cpp/sexp.cpp, variant 0): generate N s-expressions,
# parse them into linked nodes, walk them four times.
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x

DEPTH = 4
PASSES = 4


class Gen:
    def __init__(self):
        self.parts = []

    def sym(self, seed):
        r = seed
        n = 3 + r % 12
        for _ in range(n):
            r = xs_next(r)
            self.parts.append(chr(97 + r % 26))

    def gen(self, depth, seed):
        r = xs_next(seed)
        if depth == 0 or r % 4 == 0:
            if (r >> 8) % 2 == 0:
                self.sym(r)
            else:
                self.parts.append(str((r >> 16) % 100000))
            self.parts.append(" ")
            return r
        self.parts.append("(")
        kids = 2 + (r >> 24) % 4
        for _ in range(kids):
            r = self.gen(depth - 1, r)
        self.parts.append(") ")
        return r


class Node:
    __slots__ = ("kind", "name", "v", "first", "next")

    def __init__(self, kind, name, v, first, nxt):
        self.kind = kind
        self.name = name
        self.v = v
        self.first = first
        self.next = nxt


class Parser:
    def __init__(self, text):
        self.text = text
        self.pos = 0
        self.count = 0

    def skip_space(self):
        t = self.text
        while self.pos < len(t) and t[self.pos] == " ":
            self.pos += 1

    def node(self, prev):
        self.skip_space()
        self.count += 1
        t = self.text
        c = t[self.pos]
        if c == "(":
            self.pos += 1
            chain = None
            while True:
                self.skip_space()
                if t[self.pos] == ")":
                    self.pos += 1
                    break
                chain = self.node(chain)
            return Node(2, "", 0, chain, prev)
        start = self.pos
        if "0" <= c <= "9":
            v = 0
            while self.pos < len(t) and "0" <= t[self.pos] <= "9":
                v = v * 10 + (ord(t[self.pos]) - 48)
                self.pos += 1
            return Node(1, "", v, None, prev)
        while self.pos < len(t) and t[self.pos] not in " ()":
            self.pos += 1
        return Node(0, t[start:self.pos], 0, None, prev)


def walk(n, p):
    if n.kind == 0:
        return len(n.name) + ord(n.name[0]) + p
    if n.kind == 1:
        return n.v ^ p
    s = 1
    c = n.first
    while c is not None:
        s += walk(c, p)
        c = c.next
    return s


def main(count):
    g = Gen()
    seed = 12345
    for _ in range(count):
        seed = g.gen(DEPTH, seed)
    text = "".join(g.parts)
    ps = Parser(text)
    roots = []
    while True:
        ps.skip_space()
        if ps.pos >= len(text):
            break
        roots.append(ps.node(None))
    total = 0
    for p in range(PASSES):
        for r in roots:
            total += walk(r, p)
    print(len(text))
    print(ps.count)
    print(len(roots))
    print(0)
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 20000)
