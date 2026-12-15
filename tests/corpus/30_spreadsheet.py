"""A spreadsheet engine: cells hold numbers, text or formulas (=A1+B2*2,
SUM(A1:A5), IF, ROUND, CONCAT...), a formula parser with precedence, a
dependency graph with incremental recalculation in topological order, cycle
and error propagation (#DIV/0!, #REF!, #CYCLE!), and a text renderer.
"""
import math
import re

COL_RE = re.compile(r"^([A-Z]+)(\d+)$")
TOKEN = re.compile(r"\s*(?:(\d+\.?\d*)|(\"[^\"]*\")|([A-Z]+\d+(?::[A-Z]+\d+)?)|([A-Z]+)\(|(<=|>=|<>|[-+*/^&(),<>=]))")


class CellError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


def col_index(letters):
    n = 0
    for ch in letters:
        n = n * 26 + ord(ch) - 64
    return n


def col_letters(n):
    s = ""
    while n:
        n, r = divmod(n - 1, 26)
        s = chr(65 + r) + s
    return s


def expand(ref):
    if ":" not in ref:
        return [ref]
    a, b = ref.split(":")
    (ca, ra), (cb, rb) = COL_RE.match(a).groups(), COL_RE.match(b).groups()
    c1, c2 = sorted((col_index(ca), col_index(cb)))
    r1, r2 = sorted((int(ra), int(rb)))
    return [f"{col_letters(c)}{r}" for r in range(r1, r2 + 1) for c in range(c1, c2 + 1)]


def tokenize(text):
    pos, out = 0, []
    while pos < len(text):
        m = TOKEN.match(text, pos)
        if not m:
            raise CellError("#PARSE!")
        num, string, ref, func, op = m.groups()
        if num:
            out.append(("num", float(num)))
        elif string:
            out.append(("str", string[1:-1]))
        elif ref:
            out.append(("ref", ref))
        elif func:
            out.append(("func", func))
        elif op:
            out.append(("op", op))
        pos = m.end()
    out.append(("end", None))
    return out


class Formula:
    PREC = [("=", "<>", "<", ">", "<=", ">="), ("&",), ("+", "-"), ("*", "/"), ("^",)]

    def __init__(self, text):
        self.toks = tokenize(text)
        self.i = 0
        self.refs = set()
        self.tree = self.expr(0)
        if self.toks[self.i][0] != "end":
            raise CellError("#PARSE!")

    def expr(self, level):
        if level == len(self.PREC):
            return self.unary()
        left = self.expr(level + 1)
        while self.toks[self.i][0] == "op" and self.toks[self.i][1] in self.PREC[level]:
            op = self.toks[self.i][1]
            self.i += 1
            right = self.expr(level + 1) if op != "^" else self.expr(level)
            left = ("bin", op, left, right)
        return left

    def unary(self):
        if self.toks[self.i] == ("op", "-"):
            self.i += 1
            return ("neg", self.unary())
        return self.atom()

    def atom(self):
        kind, val = self.toks[self.i]
        self.i += 1
        if kind in ("num", "str"):
            return ("lit", val)
        if kind == "ref":
            for r in expand(val):
                self.refs.add(r)
            return ("ref", val)
        if kind == "func":
            args = []
            if self.toks[self.i] != ("op", ")"):
                args.append(self.expr(0))
                while self.toks[self.i] == ("op", ","):
                    self.i += 1
                    args.append(self.expr(0))
            if self.toks[self.i] != ("op", ")"):
                raise CellError("#PARSE!")
            self.i += 1
            return ("call", val, args)
        if (kind, val) == ("op", "("):
            e = self.expr(0)
            if self.toks[self.i] != ("op", ")"):
                raise CellError("#PARSE!")
            self.i += 1
            return e
        raise CellError("#PARSE!")


def num(v):
    if isinstance(v, CellError):
        raise v
    if v is None or v == "":
        return 0.0
    if isinstance(v, bool):
        return 1.0 if v else 0.0
    if isinstance(v, float):
        return v
    try:
        return float(v)
    except ValueError:
        raise CellError("#VALUE!") from None


FUNCS = {
    "SUM": lambda vals: sum(num(v) for v in vals),
    "AVERAGE": lambda vals: (sum(num(v) for v in vals) / len(vals)) if vals else (_ for _ in ()).throw(CellError("#DIV/0!")),
    "MIN": lambda vals: min(num(v) for v in vals),
    "MAX": lambda vals: max(num(v) for v in vals),
    "COUNT": lambda vals: float(sum(1 for v in vals if isinstance(v, float))),
}


class Sheet:
    def __init__(self):
        self.raw = {}
        self.formulas = {}
        self.values = {}
        self.dependents = {}
        self.recalcs = 0

    def set(self, ref, text):
        if not COL_RE.match(ref):
            raise CellError("#REF!")
        old = self.formulas.pop(ref, None)
        if old:
            for r in old.refs:
                self.dependents.get(r, set()).discard(ref)
        self.raw[ref] = text
        if isinstance(text, str) and text.startswith("="):
            try:
                f = Formula(text[1:])
                self.formulas[ref] = f
                for r in f.refs:
                    self.dependents.setdefault(r, set()).add(ref)
            except CellError as e:
                self.formulas.pop(ref, None)
                self.values[ref] = e
                return
        self.recalc(ref)

    def affected(self, start):
        order, state = [], {}

        def visit(r):
            if state.get(r) == 1:
                raise CellError("#CYCLE!")
            if state.get(r) == 2:
                return
            state[r] = 1
            for d in sorted(self.dependents.get(r, ())):
                visit(d)
            state[r] = 2
            order.append(r)

        visit(start)
        return list(reversed(order))

    def recalc(self, start):
        try:
            order = self.affected(start)
        except CellError:
            for r in self.cycle_members(start):
                self.values[r] = CellError("#CYCLE!")
            return
        for r in order:
            self.recalcs += 1
            self.values[r] = self.compute(r)

    def cycle_members(self, start):
        seen, stack = set(), [start]
        while stack:
            r = stack.pop()
            if r in seen:
                continue
            seen.add(r)
            stack.extend(self.dependents.get(r, ()))
        return sorted(seen)

    def compute(self, ref):
        if ref in self.formulas:
            try:
                v = self.eval(self.formulas[ref].tree)
                if isinstance(v, float) and (math.isinf(v) or math.isnan(v)):
                    return CellError("#NUM!")
                return v
            except CellError as e:
                return e
            except ZeroDivisionError:
                return CellError("#DIV/0!")
        text = self.raw.get(ref)
        try:
            return float(text)
        except (TypeError, ValueError):
            return text

    def get(self, ref):
        return self.values.get(ref)

    def eval(self, node):
        kind = node[0]
        if kind == "lit":
            return node[1]
        if kind == "ref":
            if ":" in node[1]:
                raise CellError("#VALUE!")
            v = self.get(node[1])
            if isinstance(v, CellError):
                raise v
            return v
        if kind == "neg":
            return -num(self.eval(node[1]))
        if kind == "bin":
            op, a, b = node[1], self.eval(node[2]), self.eval(node[3])
            if op == "&":
                return fmt(a) + fmt(b)
            if op in ("=", "<>", "<", ">", "<=", ">="):
                x, y = (num(a), num(b)) if not (isinstance(a, str) or isinstance(b, str)) else (fmt(a), fmt(b))
                return {"=": x == y, "<>": x != y, "<": x < y, ">": x > y, "<=": x <= y, ">=": x >= y}[op]
            x, y = num(a), num(b)
            if op == "/" and y == 0:
                raise CellError("#DIV/0!")
            return {"+": x + y, "-": x - y, "*": x * y, "/": x / y if y else 0, "^": x ** y}[op]
        if kind == "call":
            name, args = node[1], node[2]
            if name in FUNCS:
                vals = []
                for a in args:
                    if a[0] == "ref" and ":" in a[1]:
                        vals += [self.get(r) for r in expand(a[1])]
                    else:
                        vals.append(self.eval(a))
                vals = [v for v in vals if v is not None and v != ""] if name != "COUNT" else vals
                return FUNCS[name](vals)
            if name == "IF":
                return self.eval(args[1]) if num(self.eval(args[0])) else self.eval(args[2])
            if name == "ROUND":
                return float(round(num(self.eval(args[0])), int(num(self.eval(args[1])))))
            if name == "CONCAT":
                return "".join(fmt(self.eval(a)) for a in args)
            if name == "LEN":
                return float(len(fmt(self.eval(args[0]))))
            raise CellError("#NAME?")
        raise CellError("#VALUE!")

    def render(self, cols, rows):
        width = 11
        lines = ["     " + "".join(f"{c:^{width}}" for c in cols)]
        for r in rows:
            cells = []
            for c in cols:
                v = self.get(f"{c}{r}")
                text = fmt(v)
                cells.append(text[:width - 1].rjust(width - 1) + " " if isinstance(v, float) else text[:width - 1].ljust(width))
            lines.append(f"{r:>4} " + "".join(cells))
        return "\n".join(lines)


def fmt(v):
    if v is None:
        return ""
    if isinstance(v, CellError):
        return v.code
    if isinstance(v, bool):
        return "TRUE" if v else "FALSE"
    if isinstance(v, float):
        return str(int(v)) if v == int(v) and abs(v) < 1e15 else f"{v:.4g}"
    return str(v)


def main():
    s = Sheet()
    data = {
        "A1": "Item", "B1": "Qty", "C1": "Price", "D1": "Total",
        "A2": "Apples", "B2": "12", "C2": "0.5", "D2": "=B2*C2",
        "A3": "Pears", "B3": "7", "C3": "0.75", "D3": "=B3*C3",
        "A4": "Figs", "B4": "30", "C4": "1.2", "D4": "=ROUND(B4*C4*1.1, 2)",
        "A5": "Total", "B5": "=SUM(B2:B4)", "D5": "=SUM(D2:D4)",
        "A6": "Mean", "D6": "=AVERAGE(D2:D4)", "B6": "=MAX(B2:B4)-MIN(B2:B4)",
        "A7": "Label", "D7": '=CONCAT(A2, " x", B2, IF(D5>40, " (big)", " (small)"))',
        "A8": "Checks", "B8": "=D5/(B3-7)", "C8": "=2^3^2", "D8": "=LEN(A3)&\"!\"",
    }
    for ref, text in data.items():
        s.set(ref, text)
    print(s.render("ABCD", range(1, 9)))
    print("recalculations so far:", s.recalcs)
    before = s.recalcs
    s.set("B2", "20")
    print("after B2=20: D2", fmt(s.get("D2")), "D5", fmt(s.get("D5")), "D7", fmt(s.get("D7")), "recalcs", s.recalcs - before)
    s.set("E1", "=E3+1")
    s.set("E2", "=E1*2")
    s.set("E3", "=E2")
    print("cycle:", [fmt(s.get(r)) for r in ("E1", "E2", "E3")])
    s.set("E3", "5")
    print("cycle broken:", [fmt(s.get(r)) for r in ("E1", "E2", "E3")])
    for ref, formula in [("F1", "=1/0"), ("F2", "=F1+1"), ("F3", "=FOO(1)"), ("F4", "=A2+1"), ("F5", "=(1+2"), ("F6", "=-B2*-2")]:
        s.set(ref, formula)
        print(f"{ref} {formula:<10} -> {fmt(s.get(ref))}")
    try:
        s.set("1A", "3")
    except CellError as e:
        print("bad ref:", e.code)
    print("columns:", [col_letters(n) for n in (1, 26, 27, 52, 703)], [col_index(c) for c in ("A", "Z", "AA", "AZ", "AAA")])


if __name__ == "__main__":
    main()
