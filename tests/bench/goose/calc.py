# goose bench "calc" (bench/cpp/calc.cpp, variant 0): N small arithmetic
# expressions, one in four damaged, each parsed by recursive descent into its
# own tree and evaluated in wrapping u64; errors are exceptions caught once
# per input.
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


E_EOF, E_PAREN, E_TOKEN, E_DIV0 = 1, 2, 3, 4


class Err(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


class Num:
    __slots__ = ("v",)

    def __init__(self, v):
        self.v = v

    def eval(self):
        return self.v


class Neg:
    __slots__ = ("of",)

    def __init__(self, of):
        self.of = of

    def eval(self):
        return (-self.of.eval()) & M


class Paren:
    __slots__ = ("of",)

    def __init__(self, of):
        self.of = of

    def eval(self):
        return self.of.eval()


class Bin:
    __slots__ = ("op", "l", "r")

    def __init__(self, op, l, r):
        self.op = op
        self.l = l
        self.r = r

    def eval(self):
        a = self.l.eval()
        b = self.r.eval()
        op = self.op
        if op == "+":
            return (a + b) & M
        if op == "-":
            return (a - b) & M
        if op == "*":
            return (a * b) & M
        if b == 0:
            raise Err(E_DIV0)
        return a // b


class Calc:
    def __init__(self):
        self.text = ""
        self.pos = 0
        self.nodes = 0

    # --- generation ---
    def gen(self, out, depth, seed):
        r = xs_next(seed)
        k = r % 8
        if depth == 0 or k == 0:
            out.append(str(1 + (r >> 8) % 99))
            return r
        if k == 1:
            out.append("-")
            return self.gen(out, depth - 1, r)
        if k == 2:
            out.append("(")
            r = self.gen(out, depth - 1, r)
            out.append(")")
            return r
        r = self.gen(out, depth - 1, r)
        out.append(" " + "+-*/"[(r >> 16) % 4] + " ")
        return self.gen(out, depth - 1, xs_next(r))

    @staticmethod
    def corrupt(t, seed):
        kind = seed % 16
        if kind == 0:
            i = t.rfind(")")
            if i >= 0:
                return t[:i] + " " + t[i + 1:]
            return "#" + t[1:]
        if kind == 1:
            i = (seed >> 8) % len(t)
            return t[:i] + "#" + t[i + 1:]
        if kind == 2:
            return t[:len(t) // 2]
        if kind == 3:
            return t + " / 0"
        return t

    # --- parse ---
    def skip(self):
        t = self.text
        while self.pos < len(t) and t[self.pos] == " ":
            self.pos += 1

    def factor(self):
        self.skip()
        t = self.text
        if self.pos >= len(t):
            raise Err(E_EOF)
        c = t[self.pos]
        if "0" <= c <= "9":
            v = 0
            while self.pos < len(t) and "0" <= t[self.pos] <= "9":
                v = v * 10 + (ord(t[self.pos]) - 48)
                self.pos += 1
            self.nodes += 1
            return Num(v)
        if c == "-":
            self.pos += 1
            f = self.factor()
            self.nodes += 1
            return Neg(f)
        if c != "(":
            raise Err(E_TOKEN)
        self.pos += 1
        e = self.expr()
        self.skip()
        if self.pos >= len(t) or t[self.pos] != ")":
            raise Err(E_PAREN)
        self.pos += 1
        self.nodes += 1
        return Paren(e)

    def term(self):
        lhs = self.factor()
        t = self.text
        while True:
            self.skip()
            if self.pos >= len(t) or t[self.pos] not in "*/":
                return lhs
            op = t[self.pos]
            self.pos += 1
            rhs = self.factor()
            self.nodes += 1
            lhs = Bin(op, lhs, rhs)

    def expr(self):
        lhs = self.term()
        t = self.text
        while True:
            self.skip()
            if self.pos >= len(t) or t[self.pos] not in "+-":
                return lhs
            op = t[self.pos]
            self.pos += 1
            rhs = self.term()
            self.nodes += 1
            lhs = Bin(op, lhs, rhs)

    def run_one(self):
        try:
            self.pos = 0
            root = self.expr()
            self.skip()
            if self.pos != len(self.text):
                return E_TOKEN, 0
            return 0, root.eval()
        except Err as e:
            return e.code, 0


def main(n):
    c = Calc()
    seed = 12345
    ok = chars = 0
    errs = [0, 0, 0, 0, 0]
    total = 0
    for _ in range(n):
        seed = xs_next(seed)
        depth = 3 + seed % 4
        out = []
        s = c.gen(out, depth, seed >> 8)
        c.text = Calc.corrupt("".join(out), s)
        chars += len(c.text)
        err, v = c.run_one()
        if err == 0:
            ok += 1
            total = (total * 31 + v) & M
        else:
            errs[err] += 1
    print(chars)
    print(c.nodes)
    print(ok)
    print(errs[E_EOF])
    print(errs[E_PAREN])
    print(errs[E_TOKEN])
    print(errs[E_DIV0])
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 100000)
