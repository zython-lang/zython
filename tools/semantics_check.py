#!/usr/bin/env python3
"""Identity, equality, truth, ordering, membership and numeric semantics: python3 -I against `zy run`.

Each scenario is a function of its own in a generated program (see tools/aliasing_check.py, which
runs them: a scenario that does not compile is dropped and reported, the rest are compared). A row
evaluates one value against a table of others, printing the result or the exception's type and text.
The order of sets and the seed of `random` do not count.

    python3 tools/semantics_check.py [--zy PATH] [--out DIR] [--only TEXT] [--list]
"""
import argparse
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aliasing_check as ac  # noqa: E402

ac.IMPORTS = "import math\nimport sys\nfrom decimal import Decimal\nfrom fractions import Fraction\nfrom collections import deque\n"

SHOW = '''
def show(label, f):
    try:
        print(label, repr(f()))
    except Exception as e:
        print(label, "EXC", type(e).__name__, e)
'''

# ---- value tables ---------------------------------------------------------------------------

CORE = ["0", "1", "-1", "True", "False", "1.0", "0.0", "-0.0", "0.5", "2**53", "2**53 + 1", "float(2**53)", "10**20",
        "float(10**20)", "10**400", "float('inf')", "float('-inf')", "float('nan')"]
EXT = ["Decimal(1)", "Decimal('0.5')", "Fraction(1)", "Fraction(1, 2)", "complex(1, 0)", "complex(0, 0)"]
SPECIAL = ["float('inf')", "float('-inf')", "float('nan')", "10**400"]
NUMS = CORE + EXT


def partners(x):
    """What x is compared with: Decimal, Fraction and complex only meet finite numbers of ordinary size (their
    comparisons with inf/nan/huge values are rows of their own below)."""
    if x in CORE and x in SPECIAL:
        return CORE
    if x in CORE:
        return CORE + EXT
    return [y for y in NUMS if y not in SPECIAL]
SCALARS = ["None", "True", "False", "0", "1", "-1", "2", "255", "256", "257", "-5", "-6", "10**20", "1.0", "0.0", "''", "'a'", "'ab'",
           "b''", "()", "(1,)", "[]", "[1]", "{}", "set()", "object()", "len", "int"]
FALSY = ["[]", "{}", "set()", "''", "b''", "bytearray()", "()", "range(0)", "deque()", "frozenset()", "0", "0.0", "-0.0", "0j", "None",
         "False", "Decimal(0)", "Decimal('0.0')", "Fraction(0)", "[0]", "[[]]", "(0,)", "' '", "'0'", "'False'", "{0: 0}",
         "range(1)", "Decimal('0.1')", "Fraction(1, 3)", "float('nan')", "float('inf')", "1j", "memoryview(b'')",
         "memoryview(b'a')"]
OPS = ["==", "!=", "<", "<=", ">", ">="]

CLASSES = '''
class Both:
    def __init__(self, b, n):
        self.b, self.n = b, n
    def __bool__(self):
        return self.b
    def __len__(self):
        return self.n
class OnlyLen:
    def __init__(self, n):
        self.n = n
    def __len__(self):
        return self.n
class OnlyBool:
    def __init__(self, b):
        self.b = b
    def __bool__(self):
        return self.b
class Plain:
    pass
class Inherit(OnlyLen):
    pass
class BadBool:
    def __bool__(self):
        return 1
class IntBool:
    def __bool__(self):
        return 1.5
class LenFloat:
    def __len__(self):
        return 1.5
class LenNeg:
    def __len__(self):
        return -1
class LenBig:
    def __len__(self):
        return 2**70
class LenBool:
    def __len__(self):
        return True
class RaisesBool:
    def __bool__(self):
        raise ValueError("no truth")
class Idx:
    def __index__(self):
        return 3
'''


def expand(code):
    """show(LABEL, lambda: EXPR) lines become try/except statements (no closures in the generated program)."""
    out = []
    for line in code.split("\n"):
        if line.startswith("    show(") and ", lambda: " in line and line.endswith(")"):
            i = line.index(", lambda: ")
            lab, expr = line[len("    show("):i], line[i + len(", lambda: "):-1]
            out += ["    try:", f"        print({lab}, repr({expr}))", "    except Exception as e:",
                    f"        print({lab}, 'EXC', type(e).__name__, e)"]
        else:
            out.append(line)
    return "\n".join(out)


def block(label, code):
    code = expand(code)
    helper = SHOW.replace("\n\n", "\n") if "show(" in code else ""
    return (label, ac.wrap(label, "\n" + helper + code))


def chunks(label, rows, size=10, pre=""):
    """Blocks of at most `size` rows (lines of a function body)."""
    out = []
    size = min(size, 2)
    for i in range(0, len(rows), size):
        part = rows[i:i + size]
        out.append(block(f"{label}#{i // size}", pre + "def go():\n" + "\n".join(part) + "\ngo()"))
    return out


def identity():
    out = []
    for i, x in enumerate(SCALARS):
        rows = [f"    show({x!r} + ' is ' + {y!r}, lambda: ({x} is {y}, {x} is not {y}))" for y in ["None", "True", "False"]]
        out += chunks(f"identity:{x}", rows, 3)
    # same-expression identity
    out.append(block("identity:same-objects", """
a = [1]
b = a
c = [1]
t = (1, 2)
u = t
s = "hello"
s2 = s
print(a is b, a is c, a == c, t is u, s is s2, a is not c)
x = None
print(x is None, x is not None, x == None, None is None)
print(True is True, False is False, (1 == 1) is True, (1 == 2) is False, bool(1) is True, bool('') is False)
print((not 1) is False, (not 0) is True, (1 and True) is True, (0 or False) is False, isinstance(True, int))
print(type(True), type(1 == 1), type(True + True), True + True, True / 2, -True, ~True, True & 1, True | 2, True ^ True)
print(type(True & True), type(True | 1), type(True ^ True), type(not 0), type(1 < 2))
print(True == 1, False == 0, True is 1 if False else '-', 1 in [True], True in [1], {1: 'a'}.get(True), {True: 'a'}.get(1))
d = {}
d[1] = 'int'
d[True] = 'bool'
d[1.0] = 'float'
print(d, len(d), {0: 1, False: 2, 0.0: 3})
print(len({1, True, 1.0}), len({0, False, 0.0, -0.0}), {1, True} == {1})
"""))
    out.append(block("identity:objects", CLASSES + """
o = Plain()
p = Plain()
q = o
print(o is q, o is p, o == q, o == p, o != p, o is not p)
print(o.__eq__(p), o.__eq__(q), o.__ne__(q), Plain.__eq__(o, 3))
print(hash(o) == hash(q), id(o) == id(q), id(o) == id(p))
print((o == o), (o != o), [o] == [o], [o] == [p], (o,) == (o,), {o: 1}[q], o in [q], p in [q], [q].count(o), [q].index(o))
nan = float('nan')
print(nan is nan, nan == nan, nan != nan, [nan] == [nan], nan in [nan], (nan,) == (nan,), {nan: 1}.get(nan), [nan].count(nan), [nan].index(nan))
n2 = float('nan')
print(n2 in [nan], [nan] == [n2], max(nan, 1), max(1, nan), min(nan, 1), min(1, nan), sorted([2, nan, 1]), nan < 1, nan > 1, 1 < nan)
"""))
    return out


def equality():
    out = []
    for x in NUMS:
        rows = []
        for y in partners(x):
            ops = ", ".join(f"({x}) {op} ({y})" for op in OPS)
            rows.append(f"    show({(x + ' ~ ' + y)!r}, lambda: ({ops}))")
        out += chunks(f"equality:{x}", rows, 8)
    out += chunks("hash:numbers", [f"    show({('hash ' + x)!r}, lambda: hash({x}))" for x in NUMS], 12)
    out.append(block("equality:decimal-fraction-special", """
for x in (float('inf'), float('-inf'), float('nan'), 10**400, 2**53 + 1):
    for y in (Decimal(1), Decimal('0.5'), Fraction(1, 2), Decimal('Infinity'), Decimal('NaN')):
        try:
            print(repr(x), repr(y), x == y, x != y, x < y, x <= y, x > y, x >= y, y == x, y < x)
        except Exception as e:
            print(repr(x), repr(y), 'EXC', type(e).__name__, e)
"""))
    pairs = [(x, y) for i, x in enumerate(NUMS) for y in NUMS[i + 1:] if y in partners(x)]
    out += chunks("hash:equal-numbers-equal-hash",
                  [f"    show({('hash== ' + x + ' ~ ' + y)!r}, lambda: ((({x}) == ({y})) and (hash({x}) != hash({y}))))" for x, y in pairs], 25)
    out.append(block("equality:strings-bytes-containers", """
print('a' == 'a', 'a' == b'a', b'a' == bytearray(b'a'), bytes([97]) == b'a', 'a' != 1, 1 != 'a', None == 0, None != 0)
print([1, 2] == [1, 2], [1, 2] == (1, 2), (1, 2) == (1.0, 2.0), [1] == [True], {1: 2} == {1.0: 2.0}, {1, 2} == {2.0, 1})
print({1: 2} == {True: 2}, [[]] == [[]], ([],) == ([],), [()] == [()], {} == {}, set() == frozenset(), frozenset({1}) == {1})
print(deque([1, 2]) == deque([1, 2]), deque([1]) == [1], bytearray(b'a') == b'a', range(3) == range(3), range(0) == range(5, 5), range(3) == [0, 1, 2])
print(1 == 1.0 == True, 1 == 1.0 == 2, 0 == 0.0 == -0.0 == False, 'a' == 'a' != 'b')
print(Decimal(1) == 1, Decimal('0.5') == 0.5, Decimal('0.1') == 0.1, Fraction(1, 2) == 0.5, Fraction(1, 10) == 0.1, Fraction(1) == Decimal(1))
print(0.1 + 0.2 == 0.3, 0.1 + 0.2, abs(0.1 + 0.2 - 0.3) < 1e-9, math.isclose(0.1 + 0.2, 0.3), 2**53 == 2.0**53, 2**53 + 1 == float(2**53 + 1), 2**53 + 1 > float(2**53))
print(10**400 == float('inf'), 10**400 > float('inf'), -10**400 < float('-inf'), 10**400 < float('inf'), 10**308 < 1e308 * 10)
"""))
    return out


def ordering():
    out = []
    for x in NUMS:
        rows = [f"    show({(x + ' ' + y)!r}, lambda: (({x}) < ({y}), ({x}) <= ({y}), ({x}) > ({y}), ({x}) >= ({y}), max({x}, {y}), min({x}, {y})))"
                for y in partners(x)]
        out += chunks(f"ordering:{x}", rows, 8)
    out.append(block("ordering:mixed-types-errors", """
def go():
    for a, b in [(1, 'a'), ('a', 1), (None, 1), (1, None), ([], 1), ((), []), ([1], (1,)), ({}, {}), (set(), []), (1j, 2j), (object(), object()), ('a', b'a'), (None, None)]:
        for op in ('<', '<=', '>', '>='):
            try:
                print(op, eval('a ' + op + ' b'))
            except Exception as e:
                print(op, 'EXC', type(e).__name__, e)
go()
"""))
    out.append(block("ordering:chained", """
log = []
def v(n):
    log.append(n)
    return n
print(1 < v(2) < 3, log); log.clear()
print(3 < v(2) < v(9), log); log.clear()
print(v(1) < v(2) < v(3) < v(4), log); log.clear()
print(v(1) < v(0) < v(3) < v(4), log); log.clear()
print(1 == 1 == 1, 1 == 1 != 1, 1 < 2 > 1, 1 < 2 > 3, 3 > 2 > 1, 1 <= 1 <= 1, 1 is 1 is 1 if False else 0, 0 < 1 < 2 < 3)
print(1 in [1] in [[1]], 1 not in [2] not in [[1]], [1] == [1] == [1], 'a' < 'b' < 'c', 'b' < 'a' < 'c')
x = 5
print(0 < x < 10, 0 < x < 5, 5 <= x <= 5, not 0 < x < 3)
print([1, 2, 3] < [1, 2, 4], [1, 2] < [1, 2, 0], (1, 'a') < (1, 'b'), (2,) > (1, 99), [] < [0], 'abc' < 'abd', 'Z' < 'a', 'é' > 'z', b'a' < b'b')
print((1, 2) < (1, 2.5), (1, nan_ := float('nan')) < (1, 2), (nan_,) == (nan_,), [nan_] < [nan_], (0, nan_) < (0, nan_))
"""))
    out.append(block("ordering:sort-minmax", """
class K:
    def __init__(self, k, tag):
        self.k, self.tag = k, tag
    def __lt__(self, other):
        return self.k < other.k
    def __repr__(self):
        return f"{self.k}{self.tag}"
items = [K(2, 'a'), K(1, 'b'), K(2, 'c'), K(1, 'd'), K(3, 'e')]
print(sorted(items), sorted(items, reverse=True), sorted(items, key=lambda i: -i.k))
print(max(items), min(items), max(items, key=lambda i: i.k), min(items, key=lambda i: i.k))
print(sorted([3, 1, 2.5, True, 0, -0.0, 0.0]), sorted([(1, 'b'), (1, 'a'), (0, 'z')]), sorted('hello'), sorted({3: 1, 1: 2}), sorted([[2], [1, 5], [1]]))
print(sorted([1, 1.0, True]), sorted([True, 1, 1.0]), sorted([1.0, True, 1]), max(1, 1.0, True), max(True, 1, 1.0), min(1.0, 1, True), min(True, 1.0, 1))
print(sorted(['b', 'B', 'a', 'A', 'é', 'z']), sorted(['10', '9', '2']), sorted([10, 9, 2]), sorted(['a', 'ab', 'abc', ''], key=len, reverse=True))
print(max([1, 3, 3.0]), max([3.0, 3]), max('abc'), max([], default=7), min([], default=None), max(1, 2, key=lambda v: -v), min([(1, 2), (1, 1)]))
for f in (lambda: max([]), lambda: min([]), lambda: max(), lambda: max(1), lambda: sorted([1, 'a']), lambda: sorted([None, 1]), lambda: max([1, 'a']), lambda: min(1, 'a')):
    try:
        print(f())
    except Exception as e:
        print('EXC', type(e).__name__, e)
l = [3, 1, 2]
r = l.sort()
print(r, l, sorted(l, reverse=True), l == sorted(l), list(reversed(l)), l)
"""))
    return out


def truth():
    out = []
    rows = [f"    show({x!r}, lambda: (bool({x}), not ({x}), ({x}) and 'T', ({x}) or 'F', 'y' if ({x}) else 'n'))" for x in FALSY]
    out += chunks("truth:builtins", rows, 6)
    objs = {
        "Both(True, 0)": 0, "Both(False, 5)": 0, "Both(False, 0)": 0, "Both(True, 5)": 0, "OnlyLen(0)": 0, "OnlyLen(3)": 0,
        "OnlyBool(False)": 0, "OnlyBool(True)": 0, "Plain()": 0, "Inherit(0)": 0, "Inherit(2)": 0, "BadBool()": 0,
        "IntBool()": 0, "LenFloat()": 0, "LenNeg()": 0, "LenBig()": 0, "LenBool()": 0, "RaisesBool()": 0, "Idx()": 0,
    }
    rows = [f"    show({x!r}, lambda: (bool({x}), not ({x}), ({x}) and 'T', ({x}) or 'F'))" for x in objs]
    out += chunks("truth:objects", rows, 4, CLASSES)
    out.append(block("truth:control-flow", CLASSES + """
def t(v):
    r = []
    if v:
        r.append('if')
    else:
        r.append('else')
    n = 0
    while v and n < 2:
        n += 1
    r.append(n)
    r.append([x for x in [1, 2] if v])
    r.append(v and 1)
    r.append(v or 2)
    r.append(1 if v else 2)
    r.append(not v)
    r.append(bool(v))
    r.append(any([v]))
    r.append(all([v]))
    r.append(list(filter(None, [v, v])).__len__())
    return r
for v in [0, 1, '', 'a', [], [0], None, 0.0, Both(False, 3), OnlyLen(0), OnlyBool(False), Plain()]:
    print(type(v).__name__, t(v))
print(bool(), bool(None), bool([]), int(True), True + 1, sum([True, True, False]), True * 3, [True, False].count(1), any([]), all([]), any([0, '', None]), all([1, 'a', [0]]))
a = []
print(a or 'x', a and 'y', [] or {} or 0, 1 and 2 and 3, 0 and 1 and 2, '' or None, None or '', 0 or [] or None)
print(not [], not [0], not '', not ' ', not 0.0, not -0.0, not float('nan'), not None, not not 5)
"""))
    return out


def membership():
    out = []
    out.append(block("in:builtins", """
print('a' in 'abc', '' in 'abc', 'abc' in 'abc', 'abcd' in 'abc', 'bc' in 'abc', 'B' in 'abc', '' in '')
print(1 in [1, 2], 1.0 in [1, 2], True in [1, 2], 2 in (1, 2), '1' in [1], None in [None], None in [0], 0 in [None, False])
print(1 in {1: 2}, 1.0 in {1: 2}, True in {1: 2}, 'a' in {'a': 1}, 1 in {1, 2}, 1.0 in {1, 2}, (1, 2) in {(1, 2): 3}, [] in [[]], {} in [{}])
print(5 in range(10), 5.0 in range(10), 10 in range(10), -1 in range(10), 3 in range(0, 10, 3), 4 in range(0, 10, 3), 10**20 in range(10**21), True in range(2), 'a' in range(3))
print(97 in b'abc', b'a' in b'abc', b'' in b'abc', 3 in bytearray(b'\\x01\\x03'), 256 in range(300))
print(1 not in [1], 1 not in [2], 'x' not in 'abc', not 1 in [2], 1 in [1] == True)
print(Decimal(1) in [1], Fraction(1) in [1], 1 in [Decimal(1)], 0.5 in [Fraction(1, 2)], 1 in {Decimal(1)}, 1 in {Fraction(1): 'a'})
print(float('nan') in [float('nan')], float('inf') in [float('inf')], 0 in {-0.0}, -0.0 in {0}, 0.0 in [-0.0])
"""))
    out.append(block("in:user-classes", """
class WithContains:
    def __contains__(self, x):
        return x == 3
class WithIter:
    def __iter__(self):
        return iter([1, 2, 3])
class WithGetitem:
    def __getitem__(self, i):
        if i >= 3:
            raise IndexError
        return i * 10
class Both:
    def __contains__(self, x):
        return 'contains'
    def __iter__(self):
        return iter([1])
class ContainsIsTruthy:
    def __contains__(self, x):
        return []
class Nothing:
    pass
class IterRaises:
    def __iter__(self):
        raise ValueError('boom')
for obj in (WithContains(), WithIter(), WithGetitem(), Both(), ContainsIsTruthy(), Nothing(), IterRaises()):
    for probe in (3, 20, 5):
        try:
            print(type(obj).__name__, probe, probe in obj, probe not in obj)
        except Exception as e:
            print(type(obj).__name__, probe, 'EXC', type(e).__name__, e)
print(list(WithGetitem()), list(WithIter()), [x for x in WithGetitem()], tuple(WithGetitem()), sum(WithIter()), max(WithGetitem()))
print(any(x > 1 for x in WithIter()), 2 in iter([1, 2]), 5 in (i for i in range(10)))
it = iter([1, 2, 3])
print(2 in it, list(it))
"""))
    return out


def numeric():
    out = []
    ints = ["7", "-7", "0", "2", "-2", "10**20", "-10**20"]
    flts = ["7.5", "-7.5", "0.0", "-0.0", "2.5", "float('inf')", "float('-inf')", "float('nan')"]
    both = ints + flts
    for op in ("//", "%"):
        rows = [f"    show({(a + ' ' + op + ' ' + b)!r}, lambda: ({a}) {op} ({b}))" for a in both for b in both]
        out += chunks(f"numeric:{op}", rows, 16)
    out += chunks("numeric:divmod", [f"    show({('divmod ' + a + ' ' + b)!r}, lambda: divmod({a}, {b}))" for a in both for b in both], 16)
    out += chunks("numeric:truediv", [f"    show({(a + ' / ' + b)!r}, lambda: ({a}) / ({b}))" for a in both for b in both], 16)
    for op in ("+", "-", "*"):
        rows = [f"    show({(a + ' ' + op + ' ' + b)!r}, lambda: ({a}) {op} ({b}))" for a in both for b in both]
        out += chunks(f"numeric:{op}", rows, 16)
    pw = []
    bases = ["0", "1", "-1", "2", "-2", "3", "10", "0.0", "-0.0", "2.0", "-8.0", "0.5", "float('inf')", "float('-inf')", "float('nan')", "True", "10**3"]
    exps = ["0", "1", "-1", "2", "-2", "3", "0.5", "-0.5", "1.5", "100", "-100", "float('inf')", "float('-inf')", "float('nan')", "10**3", "True"]
    for a in bases:
        for b in exps:
            pw.append(f"    show({(a + ' ** ' + b)!r}, lambda: ({a}) ** ({b}))")
    out += chunks("numeric:pow", pw, 16)
    out.append(block("numeric:pow3", """
def go():
    for a, b, m in [(2, 10, 1000), (3, 100, 7), (-3, 3, 5), (3, -1, 7), (2, -2, 5), (0, 0, 1), (0, 0, 5), (5, 0, 1), (2, 10, -7), (-2, 10, -7), (10**20, 10**20, 97), (7, 10**30, 10**9 + 7), (2, 3, 0), (2.0, 3, 5), (2, 3.0, 5), (2, 3, 5.0), (4, -1, 8), (3, -1, 1), (2, 5, True), (True, 5, 7), (-1, 10**20 + 1, 3)]:
        try:
            print(a, b, m, pow(a, b, m))
        except Exception as e:
            print(a, b, m, 'EXC', type(e).__name__, e)
    print(pow(2, 100), pow(-2, 101), pow(10, 20), pow(2, -1), pow(2.0, 3), pow(0, 0), pow(0.0, 0), pow(0, -1) if False else '')
go()
"""))
    out.append(block("numeric:round", """
def go():
    vals = [0.5, 1.5, 2.5, 3.5, -0.5, -1.5, -2.5, 0.4, 0.6, -0.4, 2.675, 1.005, 0.125, 0.375, 1e15 + 0.5, 123456.789, 1e22, 1e-20, 5e-324, 1.7976931348623157e308, float('inf'), float('-inf'), float('nan'), 0.0, -0.0, 2**53 + 0.0, 4503599627370497.5, 0.1 + 0.2]
    for v in vals:
        for nd in (None, 0, 1, 2, -1, -2, 10, 20, 400, -400):
            try:
                r = round(v) if nd is None else round(v, nd)
                print('round', v, nd, repr(r), type(r).__name__)
            except Exception as e:
                print('round', v, nd, 'EXC', type(e).__name__, e)
    for v in [0, 5, 15, 25, 35, -5, -15, -25, 123456, -123456, 10**20 + 5, 7, True]:
        for nd in (None, 0, 1, -1, -2, -3, -30):
            try:
                r = round(v) if nd is None else round(v, nd)
                print('round', v, nd, repr(r), type(r).__name__)
            except Exception as e:
                print('round', v, nd, 'EXC', type(e).__name__, e)
    for v in ['Decimal("2.5")', 'Decimal("3.5")', 'Fraction(5, 2)', 'Fraction(7, 2)', 'Fraction(-5, 2)']:
        for nd in (None, 0, 1):
            try:
                r = round(eval(v)) if nd is None else round(eval(v), nd)
                print('round', v, nd, repr(r), type(r).__name__)
            except Exception as e:
                print('round', v, nd, 'EXC', type(e).__name__, e)
    print(math.floor(-0.5), math.ceil(-0.5), math.floor(2.5), math.ceil(2.5), math.trunc(-2.7), int(-2.7), math.floor(float('inf')) if False else '', math.floor(10**20 + 0.5))
go()
"""))
    out.append(block("numeric:int-conversions", """
def go():
    for v in ['1e15', '1e16', '1e18', '1.5e19', '1e22', '1e300', '-1e22', '2.0**63', '2.0**64', '-2.0**63', '2.0**53 + 2', '0.99999999999999999', '-0.5', '1e308 * 10', "-float('inf')", "float('nan')", 'float(2**100)', '1e23', '12345678901234567890.0', '4.35 * 100', '2.5e-5']:
        for f in ('int', 'float', 'math.floor', 'math.ceil', 'math.trunc', 'round', 'str', 'repr', 'abs', 'bool', 'hash', 'float.hex', 'float.is_integer', 'float.as_integer_ratio'):
            try:
                print(f, v, repr(eval(f)(eval(v))))
            except Exception as e:
                print(f, v, 'EXC', type(e).__name__, e)
    for s in ['10', ' 10 ', '1_000', '0x1f', '-0', '+5', '1e3', '١٢٣', '', '1.5', '9' * 30, '-' + '9' * 30]:
        for f in ('int', 'float'):
            try:
                print(f, repr(s), repr(eval(f)(s)))
            except Exception as e:
                print(f, repr(s), 'EXC', type(e).__name__, e)
    print(int('ff', 16), int('0b101', 0), int('z', 36), int(True), int(3.99), int(-3.99), int(10**25 + 0.0), int(b'12'), int(' 7\\n'), float(' 1.5 '), float('1e400'), float('-1e400'), float('nan'), float('INF'), float('-iNf'), float(10**20), float(2**1000))
    for s in ['float(10**400)', 'int(float("inf"))', 'int(float("nan"))', 'int("1.5")', 'int(None)', 'float("abc")', 'float(None)', 'int([])', 'int("1", 1)', 'int(1, 10)', 'float("1_0")', 'float("0x10")', 'int(1e400)']:
        try:
            print(s, eval(s))
        except Exception as e:
            print(s, 'EXC', type(e).__name__, e)
go()
"""))
    out.append(block("numeric:bigint", """
def go():
    a = 2**62
    b = 2**63
    c = 2**64
    for x in (a - 1, a, b - 1, b, c - 1, c, -a, -b, -b - 1, 10**18, 10**19, 3037000499, 3037000500, 4294967296, 2**31, 2**32, 2**15, 2**16):
        print(x, x + x, x - (-x), x * x, x * 3, -x, abs(-x), x * -x, x // 3, x % 7, x ** 2, x << 1, x >> 1, x & 0xff, x | 1, x ^ -1, ~x, x.bit_length(), str(x)[-3:], hex(x)[-3:], x * 1.0, x / 3, x == float(x), int(float(x)) == x)
    f = 1
    for i in range(1, 30):
        f *= i
    print(f, f // 10**20, f % 10**9 + 7, -f // 7, -f % 7, divmod(-f, 10**10), divmod(f, -10**10), f ** 2 % 1000003, pow(f, 3, 10**9 + 9))
    print((2**200) // (2**100), (2**200) % (3**50), (10**30) // 7, (-10**30) // 7, (10**30) % -7, -(10**30) % 7, (10**30) / (10**29), (10**400) / (10**399), 10**400 // 10**399, (2**1000) >> 990, 1 << 100, 5 << 70 >> 70)
    print(9223372036854775807 + 1, -9223372036854775808 - 1, 9223372036854775807 * 2, -9223372036854775808 * -1, -(-9223372036854775808), abs(-9223372036854775808), -9223372036854775808 // -1, 9223372036854775807 + 9223372036854775807, 3037000500 * 3037000500)
    print(sum([2**62, 2**62, 2**62]), sum(range(10**6)), max(2**63, 1), min(-2**63 - 1, 0), [2**64 > 2**63, 2**64 == 2**64, 2**64 < 2**64 + 1])
    x = 1
    for i in range(70):
        x = x * 3 + 1
    print(x, x.bit_length(), x % 1000, str(x)[:5])
    n = 10**15
    print(n * n, n * n * n, (n * 10) ** 3, n * 10**4 * 10**4 * 10**4)
go()
"""))
    out.append(block("numeric:negative-zero-nan-inf", """
def go():
    nz = -0.0
    print(nz, repr(nz), str(nz), nz == 0.0, nz is 0.0 if False else '', 0.0 * -1, -0.0 * 0, -0.0 + 0.0, 0.0 - 0.0, -0.0 - 0.0, -(0.0), -(-0.0), abs(nz), math.copysign(1, nz), math.copysign(1, 0.0), math.atan2(nz, -1), math.atan2(0.0, -1), math.sqrt(nz), round(nz), round(-0.4), int(nz), min(0.0, nz), min(nz, 0.0), max(0.0, nz), max(nz, 0.0), sorted([0.0, nz]), sorted([nz, 0.0]), 1 / 3 * nz, float('%.1f' % nz), '%s %r %d' % (nz, nz, nz), format(nz, '.2f'), f'{nz}', f'{nz:+}', f'{0.0:+}')
    inf = float('inf')
    nan = float('nan')
    print(inf, -inf, inf + 1, inf - inf, inf * 0, inf / inf, inf * -1, -inf < inf, inf == inf, inf > 10**400, 10**400 < inf, inf ** 0, 1 ** inf, 1 ** nan, nan ** 0, 0 * inf if False else '', nan == nan, nan != nan, nan < nan, nan <= nan, math.isnan(nan), math.isinf(-inf), math.isfinite(1e308), math.inf == inf, repr(nan), repr(-nan), str(inf), -inf % 3 if False else '')
    for a, b in [(inf, 2), (-inf, 2), (2, inf), (2, -inf), (-2, inf), (-2, -inf), (inf, inf), (nan, 1), (1, nan), (0.0, inf), (-0.0, inf), (5.5, inf), (-5.5, inf), (5.5, -inf), (-5.5, -inf)]:
        for op in ('//', '%'):
            try:
                print(a, op, b, eval('a ' + op + ' b'))
            except Exception as e:
                print(a, op, b, 'EXC', type(e).__name__, e)
        try:
            print('divmod', a, b, divmod(a, b))
        except Exception as e:
            print('divmod', a, b, 'EXC', type(e).__name__, e)
    print(math.fmod(-7, 3), math.fmod(7, -3), math.fmod(-0.0, 1), math.remainder(7, 3), math.remainder(-7, 3), math.floor(-7 / 2), -7 // 2, -7 % 2, 7 // -2, 7 % -2, -7 // -2, -7 % -2, 7.5 // 2, -7.5 // 2, 7.5 % -2, -7.5 % 2, 1e300 * 1e10, -1e300 * 1e10, 1e-320 / 1e10, 5e-324 / 2, 5e-324 * 0.5)
    print(0.1 + 0.2, 0.1 * 3, 1 / 3, 2 / 3, 1e16, 1e-5, 1e-4, 123456789012345678.0, 1.5e300, 0.000001, 1e22, 1e21, 123456789.123456789, 100.0, 1e2, 5e-324, 1.7976931348623157e308, 2.5e-5, float(1 << 70), 3.14159265358979323846, 1e15 + 0.3, 4.35 * 100, 1.1 + 2.2, 3 * 1.1)
go()
"""))
    out.append(block("numeric:hash", """
def go():
    for v in ['0', '1', '-1', '2', '-2', '255', '2**30', '2**31', '2**32', '2**61 - 1', '2**61', '2**61 + 1', '2**62', '2**64', '-2**61', '10**20', '-10**20', '2**100', 'True', 'False', '0.0', '-0.0', '1.0', '-1.0', '0.5', '2.5', '1e20', '1e300', "float('inf')", "float('-inf')", 'Decimal(1)', 'Decimal("0.5")', 'Decimal("2.5")', 'Fraction(1)', 'Fraction(1, 2)', 'Fraction(-1, 3)', '1+0j', '2j', '"a"', 'b"a"', '()', '(1,)', '(1, 2)', '((),)', 'frozenset()', 'frozenset({1})', 'None']:
        try:
            print(v, hash(eval(v)))
        except Exception as e:
            print(v, 'EXC', type(e).__name__, e)
    print(hash(1) == hash(1.0) == hash(True) == hash(Fraction(1)) == hash(Decimal(1)) == hash(1 + 0j), hash(2**61 - 1), hash(-1), hash(-2), hash(float('inf')), hash(-float('inf')), hash(0) == hash(-0.0) == hash(False), hash(0.5) == hash(Fraction(1, 2)) == hash(Decimal('0.5')))
    print(hash(2**53) == hash(float(2**53)), hash(10**20) == hash(1e20), hash(-3) == hash(-3.0), hash((1, 2)) == hash((1.0, 2.0)), hash(frozenset([1, 2])) == hash(frozenset([2, 1])))
    for v in ['[]', '{}', 'set()', '[1]', 'bytearray()', 'deque()']:
        try:
            hash(eval(v))
        except Exception as e:
            print(v, 'EXC', type(e).__name__, e)
go()
"""))
    out.append(block("numeric:int-ops-misc", """
def go():
    print(7 // 2, -7 // 2, 7 // -2, -7 // -2, 7 % 2, -7 % 2, 7 % -2, -7 % -2, divmod(7, 2), divmod(-7, 2), divmod(7, -2), divmod(-7, -2), 0 // 5, 0 % 5, -0 // 5)
    print(7 / 2, -7 / 2, 6 / 3, 1 / 3, 10**30 / 10**10, 2**1023 / 2**1020, 1 / 2**1060 if False else '', True / True, 3 // True, 3 % True, 3 ** True, 3 << True, 3 & True, True << 70)
    print(abs(-5), abs(-5.5), abs(True), abs(-0.0), abs(-2**63), abs(-10**20), -(-5), +5, +(-5), ~5, ~-5, ~0, ~True, -True, +True)
    print(1 << 0, 1 << 64, 1 >> 64, -1 >> 100, -5 >> 1, -1 << 3, 5 >> 0, 0 << 100, (1 << 100) >> 99, -(1 << 100) >> 99)
    for expr in ['1 << -1', '1 >> -1', '1 << 10**20', '1 // 0', '1 % 0', '1.0 // 0', '1.0 % 0', '1 / 0', '1.0 / 0', 'divmod(1, 0)', 'divmod(1.0, 0)', '0 ** -1', '0.0 ** -1', '0 ** -1.0', '(-8) ** 0.5', '(-8) ** (1/3)', '2 ** 10000 * 1.0', '10 ** 400 * 1.0', '2.0 ** 10000', '10.0 ** 400', 'float(10**310)', '10**400 / 1', 'math.sqrt(-1)', 'math.log(0)', 'math.log(-1)', 'math.exp(1000)', 'math.factorial(-1)', 'math.factorial(20)', 'math.factorial(25)', 'math.gcd(-12, 18)', 'math.gcd(0, 0)', 'math.lcm(4, 6)', 'math.isqrt(10**30)', 'math.isqrt(-1)', 'math.comb(50, 25)', 'math.perm(10, 3)', 'math.prod([2**40, 2**40])', 'math.fsum([0.1] * 10)', 'sum([0.1] * 10)', 'math.hypot(3, 4)', 'math.floor(2**70 + 0.5)', 'math.ceil(-2**70 - 0.5)', 'int.from_bytes(b"\\\\x01\\\\x00", "big")', '(1000).to_bytes(2, "little")', '(255).bit_length()', '(-255).bit_length()', '(0).bit_length()', '(2**100).bit_count()', '(7).conjugate()', '5 .real', '5 .imag', '(3).numerator', '(3.5).is_integer()', '(3.5).as_integer_ratio()', '(0.1).hex()', 'float.fromhex("0x1.8p1")', '(1.5).__trunc__()', 'int.__floordiv__(7, 2)', '7 .__rfloordiv__(2)', 'int.__add__(1, 2.0)', '(1).__eq__(1.0)', '(1.0).__eq__(1)', '(1).__lt__("a")']:
        try:
            print(expr, repr(eval(expr)))
        except Exception as e:
            print(expr, 'EXC', type(e).__name__, e)
go()
"""))
    out.append(block("numeric:formatting", """
def go():
    for v in [0, 1, -1, 255, 10**20, -10**20, 1.5, -0.0, 0.1 + 0.2, 1e16, 1e22, 1e-7, 123456.789, 2.5, 3.5, float('inf'), float('nan'), True, 1 / 3, 100.0, 1234567.891]:
        for spec in ['', 'd', 'f', '.2f', '10.3f', '<10', '>10', '^10', '+', '+.1f', ' ', '08.2f', ',', '_', ',.2f', 'e', '.3e', 'E', 'g', '.3g', 'G', 'x', 'X', 'o', 'b', '#x', '#b', '#o', '%', '.1%', 'n', 'c', '5d', '+d', 'F', '.0f', '.0e', '#.0f', '.10g', '010d', '=+8.2f']:
            try:
                print(repr(v), repr(spec), repr(format(v, spec)))
            except Exception as e:
                print(repr(v), repr(spec), 'EXC', type(e).__name__, e)
    print('%d %5d %-5d| %05d %+d %x %X %o %e %E %f %.3f %g %G %s %r %a %c %%' % (42, 42, 42, 42, 42, 255, 255, 8, 12345.678, 12345.678, 1.5, 2.0 / 3, 0.00001234, 1e20, 'x', 'y', 'z', 65))
    print('%s %s %s %r' % (1.0, 1e16, 10**20, 1.0), '%10.4f|%-10.2f|' % (3.14159, 2.71828), '%i %u' % (5, 7), '%.0f %.0f %.0f %.0f' % (0.5, 1.5, 2.5, 3.5), '%5.1f' % -0.04, '%d' % 3.99, '%d' % -3.99, '%x' % -255, '%s' % (1,), '%s' % [1])
    print(str(1.0), str(1e16), str(10**20), str(-0.0), repr(1e-7), str(123456789012345678), str(1.0e15), str(1.5e-10), str(float(10**15)), str(float(10**16)), str(2.0**70), str(0.1 + 0.7), repr(0.1 * 3), str(5e-324), str(1 / 7))
go()
"""))
    return out


def programs():
    return [(name, fn()) for name, fn in (("identity", identity), ("equality", equality), ("ordering", ordering),
                                          ("truth", truth), ("membership", membership), ("numeric", numeric))]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zy", default=os.path.join(ac.ROOT, "zig-out", "bin", "zy"))
    ap.add_argument("--out")
    ap.add_argument("--only", default="")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args()
    progs = [p for p in programs() if a.only in p[0]]
    if a.list:
        for n, b in progs:
            print(n, len(b))
        return
    out = a.out or tempfile.mkdtemp(prefix="semantics_")
    bad = ac.check_programs(progs, a.zy, out)
    print(f"programs in {out}; {bad} with differences")


if __name__ == "__main__":
    main()
