"""A tiny SQL engine over in-memory tables: a tokenizer, a parser for
SELECT with JOIN, WHERE (and/or/not, comparisons, LIKE, IN, IS NULL),
GROUP BY with aggregates, HAVING, ORDER BY and LIMIT, plus INSERT and
UPDATE, and a table printer.
"""
import re
from collections import defaultdict


class SqlError(Exception):
    pass


TOKEN = re.compile(r"\s*(?:(\d+\.\d+|\d+)|('(?:[^']|'')*')|([A-Za-z_][A-Za-z_0-9]*(?:\.[A-Za-z_][A-Za-z_0-9]*)?)|(<=|>=|<>|!=|[=<>(),*+\-/]))")
KEYWORDS = {"select", "from", "where", "and", "or", "not", "join", "on", "group", "by", "order", "asc", "desc",
            "limit", "as", "like", "in", "is", "null", "having", "insert", "into", "values", "update", "set",
            "count", "sum", "avg", "min", "max", "distinct"}


def tokenize(sql):
    pos = 0
    out = []
    sql = sql.strip().rstrip(";")
    while pos < len(sql):
        m = TOKEN.match(sql, pos)
        if not m or m.end() == pos:
            raise SqlError(f"bad input near {sql[pos:pos + 10]!r}")
        num, string, name, sym = m.groups()
        if num:
            out.append(("num", float(num) if "." in num else int(num)))
        elif string:
            out.append(("str", string[1:-1].replace("''", "'")))
        elif name:
            low = name.lower()
            out.append(("kw", low) if low in KEYWORDS else ("name", name))
        else:
            out.append(("sym", sym))
        pos = m.end()
    out.append(("end", None))
    return out


class Parser:
    def __init__(self, tokens):
        self.t = tokens
        self.i = 0

    def peek(self, kind=None, value=None):
        k, v = self.t[self.i]
        return (kind is None or k == kind) and (value is None or v == value)

    def take(self, kind=None, value=None):
        if not self.peek(kind, value):
            k, v = self.t[self.i]
            raise SqlError(f"expected {value or kind}, found {v!r}")
        tok = self.t[self.i]
        self.i += 1
        return tok[1]

    def accept(self, kind, value=None):
        if self.peek(kind, value):
            self.i += 1
            return True
        return False

    def statement(self):
        if self.accept("kw", "select"):
            return self.select()
        if self.accept("kw", "insert"):
            self.take("kw", "into")
            table = self.take("name")
            self.take("kw", "values")
            rows = []
            while True:
                self.take("sym", "(")
                vals = [self.expr()]
                while self.accept("sym", ","):
                    vals.append(self.expr())
                self.take("sym", ")")
                rows.append(vals)
                if not self.accept("sym", ","):
                    break
            return ("insert", table, rows)
        if self.accept("kw", "update"):
            table = self.take("name")
            self.take("kw", "set")
            sets = []
            while True:
                col = self.take("name")
                self.take("sym", "=")
                sets.append((col, self.expr()))
                if not self.accept("sym", ","):
                    break
            where = self.expr() if self.accept("kw", "where") else None
            return ("update", table, sets, where)
        raise SqlError("expected SELECT, INSERT or UPDATE")

    def select(self):
        distinct = self.accept("kw", "distinct")
        cols = [self.column()]
        while self.accept("sym", ","):
            cols.append(self.column())
        self.take("kw", "from")
        tables = [self.take("name")]
        joins = []
        while self.accept("kw", "join"):
            other = self.take("name")
            self.take("kw", "on")
            joins.append((other, self.expr()))
        where = self.expr() if self.accept("kw", "where") else None
        group = []
        if self.accept("kw", "group"):
            self.take("kw", "by")
            group = [self.expr()]
            while self.accept("sym", ","):
                group.append(self.expr())
        having = self.expr() if self.accept("kw", "having") else None
        order = []
        if self.accept("kw", "order"):
            self.take("kw", "by")
            while True:
                e = self.expr()
                desc = self.accept("kw", "desc")
                self.accept("kw", "asc")
                order.append((e, desc))
                if not self.accept("sym", ","):
                    break
        limit = self.take("num") if self.accept("kw", "limit") else None
        if not self.peek("end"):
            raise SqlError(f"unexpected {self.t[self.i][1]!r}")
        return ("select", distinct, cols, tables[0], joins, where, group, having, order, limit)

    def column(self):
        if self.accept("sym", "*"):
            return ("star", None)
        e = self.expr()
        alias = self.take("name") if self.accept("kw", "as") else None
        return (e, alias)

    def expr(self):
        left = self.and_expr()
        while self.accept("kw", "or"):
            left = ("or", left, self.and_expr())
        return left

    def and_expr(self):
        left = self.not_expr()
        while self.accept("kw", "and"):
            left = ("and", left, self.not_expr())
        return left

    def not_expr(self):
        if self.accept("kw", "not"):
            return ("not", self.not_expr())
        return self.comparison()

    def comparison(self):
        left = self.additive()
        for op in ("=", "<>", "!=", "<=", ">=", "<", ">"):
            if self.accept("sym", op):
                return ("cmp", "!=" if op == "<>" else op, left, self.additive())
        if self.accept("kw", "like"):
            return ("like", left, self.additive())
        if self.accept("kw", "in"):
            self.take("sym", "(")
            items = [self.additive()]
            while self.accept("sym", ","):
                items.append(self.additive())
            self.take("sym", ")")
            return ("in", left, items)
        if self.accept("kw", "is"):
            neg = self.accept("kw", "not")
            self.take("kw", "null")
            return ("isnull", left, neg)
        return left

    def additive(self):
        left = self.term()
        while self.peek("sym", "+") or self.peek("sym", "-"):
            op = self.take("sym")
            left = ("arith", op, left, self.term())
        return left

    def term(self):
        left = self.atom()
        while self.peek("sym", "*") or self.peek("sym", "/"):
            op = self.take("sym")
            left = ("arith", op, left, self.atom())
        return left

    def atom(self):
        if self.peek("num") or self.peek("str"):
            return ("lit", self.take())
        if self.accept("kw", "null"):
            return ("lit", None)
        if self.accept("sym", "("):
            e = self.expr()
            self.take("sym", ")")
            return e
        for agg in ("count", "sum", "avg", "min", "max"):
            if self.accept("kw", agg):
                self.take("sym", "(")
                arg = None if self.accept("sym", "*") else self.expr()
                self.take("sym", ")")
                return ("agg", agg, arg)
        if self.peek("name"):
            return ("col", self.take("name"))
        raise SqlError(f"unexpected {self.t[self.i][1]!r}")


def lookup(row, name):
    if name in row:
        return row[name]
    matches = [k for k in row if k.endswith("." + name)]
    if len(matches) == 1:
        return row[matches[0]]
    if not matches:
        raise SqlError(f"no column {name!r}")
    raise SqlError(f"ambiguous column {name!r}")


def evaluate(e, row, group=None):
    kind = e[0]
    if kind == "lit":
        return e[1]
    if kind == "col":
        return lookup(row, e[1])
    if kind == "agg":
        rows = group if group is not None else [row]
        vals = [r for r in rows] if e[2] is None else [evaluate(e[2], r) for r in rows]
        if e[1] == "count":
            return len([v for v in vals if v is not None])
        vals = [v for v in vals if v is not None]
        if not vals:
            return None
        return {"sum": sum, "min": min, "max": max, "avg": lambda v: round(sum(v) / len(v), 2)}[e[1]](vals)
    if kind == "arith":
        a, b = evaluate(e[2], row, group), evaluate(e[3], row, group)
        if a is None or b is None:
            return None
        return {"+": a + b, "-": a - b, "*": a * b, "/": a / b if b else None}[e[1]]
    if kind == "cmp":
        a, b = evaluate(e[2], row, group), evaluate(e[3], row, group)
        if a is None or b is None:
            return False
        return {"=": a == b, "!=": a != b, "<": a < b, ">": a > b, "<=": a <= b, ">=": a >= b}[e[1]]
    if kind == "and":
        return evaluate(e[1], row, group) and evaluate(e[2], row, group)
    if kind == "or":
        return evaluate(e[1], row, group) or evaluate(e[2], row, group)
    if kind == "not":
        return not evaluate(e[1], row, group)
    if kind == "like":
        pattern = "^" + re.escape(evaluate(e[2], row)).replace("%", ".*").replace("_", ".") + "$"
        value = evaluate(e[1], row)
        return value is not None and re.match(pattern, value, re.I) is not None
    if kind == "in":
        return evaluate(e[1], row) in [evaluate(x, row) for x in e[2]]
    if kind == "isnull":
        is_null = evaluate(e[1], row) is None
        return not is_null if e[2] else is_null
    raise SqlError(f"cannot evaluate {kind}")


def has_agg(e):
    return isinstance(e, tuple) and (e[0] == "agg" or any(has_agg(x) for x in e[1:] if isinstance(x, (tuple, list))))


def name_of(e):
    if e[0] == "col":
        return e[1].split(".")[-1]
    if e[0] == "agg":
        return f"{e[1]}({'*' if e[2] is None else name_of(e[2])})"
    return "expr"


class Database:
    def __init__(self):
        self.tables = {}

    def create(self, name, columns, rows=()):
        self.tables[name] = {"columns": columns, "rows": [dict(zip(columns, r)) for r in rows]}

    def scan(self, name):
        if name not in self.tables:
            raise SqlError(f"no table {name!r}")
        return [{f"{name}.{k}": v for k, v in r.items()} for r in self.tables[name]["rows"]]

    def execute(self, sql):
        st = Parser(tokenize(sql)).statement()
        if st[0] == "insert":
            _, table, rows = st
            cols = self.tables[table]["columns"]
            for vals in rows:
                if len(vals) != len(cols):
                    raise SqlError(f"{table} has {len(cols)} columns, got {len(vals)} values")
                self.tables[table]["rows"].append(dict(zip(cols, (evaluate(v, {}) for v in vals))))
            return [("inserted",), (len(rows),)]
        if st[0] == "update":
            _, table, sets, where = st
            n = 0
            for raw in self.tables[table]["rows"]:
                row = {f"{table}.{k}": v for k, v in raw.items()}
                if where is None or evaluate(where, row):
                    for col, e in sets:
                        raw[col] = evaluate(e, row)
                    n += 1
            return [("updated",), (n,)]
        _, distinct, cols, table, joins, where, group, having, order, limit = st
        rows = self.scan(table)
        for other, cond in joins:
            right = self.scan(other)
            rows = [{**l, **r} for l in rows for r in right if evaluate(cond, {**l, **r})]
        if where is not None:
            rows = [r for r in rows if evaluate(where, r)]
        if group or any(c[0] != "star" and has_agg(c[0]) for c in cols):
            buckets = defaultdict(list)
            for r in rows:
                buckets[tuple(evaluate(g, r) for g in group)].append(r)
            groups = [(rs[0] if rs else {}, rs) for rs in buckets.values()] or [({}, [])]
            if having is not None:
                groups = [(r, rs) for r, rs in groups if evaluate(having, r, rs)]
        else:
            groups = [(r, None) for r in rows]
        header = []
        for e, alias in cols:
            if e == "star":
                header.extend(k.split(".")[-1] for k in (rows[0] if rows else {}))
            else:
                header.append(alias or name_of(e))
        out = []
        for r, rs in groups:
            vals = []
            for e, alias in cols:
                if e == "star":
                    vals.extend(r.values())
                else:
                    vals.append(evaluate(e, r, rs))
            out.append((tuple(vals), r, rs))
        if distinct:
            seen = set()
            out = [o for o in out if not (o[0] in seen or seen.add(o[0]))]
        for e, desc in reversed(order):
            def key(o, e=e):
                try:
                    v = o[0][header.index(name_of(e))] if e[0] in ("col", "agg") and name_of(e) in header else evaluate(e, o[1], o[2])
                except SqlError:
                    v = evaluate(e, o[1], o[2])
                return (v is None, v)
            out.sort(key=key, reverse=desc)
        if limit is not None:
            out = out[:limit]
        return [tuple(header)] + [o[0] for o in out]


def show(result):
    cells = [[("NULL" if v is None else str(v)) for v in row] for row in result]
    widths = [max(len(r[i]) for r in cells) for i in range(len(cells[0]))]
    lines = [" | ".join(c.ljust(w) for c, w in zip(cells[0], widths)), "-+-".join("-" * w for w in widths)]
    for row in cells[1:]:
        lines.append(" | ".join(c.rjust(w) if c.replace(".", "").lstrip("-").isdigit() else c.ljust(w) for c, w in zip(row, widths)))
    return "\n".join(lines)


def main():
    db = Database()
    db.create("emp", ["id", "name", "dept", "salary", "manager"], [
        (1, "Ada", "eng", 120, None), (2, "Grace", "eng", 135, 1), (3, "Linus", "ops", 98, 1),
        (4, "Barbara", "eng", 110, 2), (5, "Ken", "ops", 101, 3), (6, "Margaret", "sci", 150, None),
        (7, "Dennis", "sci", None, 6)])
    db.create("dept", ["code", "title", "floor"], [("eng", "Engineering", 3), ("ops", "Operations", 1), ("sci", "Science", 4)])
    queries = [
        "SELECT name, salary FROM emp WHERE salary > 100 ORDER BY salary DESC",
        "SELECT dept, count(*) AS n, avg(salary) AS mean, max(salary) FROM emp GROUP BY dept ORDER BY dept",
        "SELECT name, title, floor FROM emp JOIN dept ON emp.dept = dept.code WHERE floor >= 3 ORDER BY name LIMIT 4",
        "SELECT name FROM emp WHERE name LIKE '%a%' AND NOT dept IN ('ops')",
        "SELECT name FROM emp WHERE salary IS NULL OR manager IS NULL ORDER BY id",
        "SELECT dept, sum(salary) AS total FROM emp GROUP BY dept HAVING sum(salary) > 200 ORDER BY total DESC",
        "SELECT DISTINCT dept FROM emp ORDER BY dept DESC",
        "SELECT count(*), min(salary), sum(salary * 2) FROM emp",
        "INSERT INTO emp VALUES (8, 'Guido', 'eng', 140, 2), (9, 'Tim', 'sci', 99, 6)",
        "UPDATE emp SET salary = salary + 10 WHERE dept = 'ops'",
        "SELECT name, salary FROM emp WHERE dept = 'ops' OR id > 7 ORDER BY salary",
        "SELECT * FROM dept WHERE floor < 4",
        "SELECT nope FROM emp",
        "SELECT name FROM emp WHERE",
        "SELECT name FROM ghosts",
        "INSERT INTO emp VALUES (10, 'x')",
    ]
    for q in queries:
        print("sql>", q)
        try:
            print(show(db.execute(q)))
        except SqlError as e:
            print("error:", e)
        print()


if __name__ == "__main__":
    main()
