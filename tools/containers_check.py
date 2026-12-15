#!/usr/bin/env python3
"""Container semantics (list, tuple, dict, set, frozenset, deque, Counter, OrderedDict, defaultdict): python3 -I against `zy run`.

Same technique as tools/text_check.py (rows from there; a row is an expression, printed, or a '!' statement; every scenario a function
of its own in a generated program; a scenario that does not compile is dropped and reported). Rows that mutate use `op(setup, call)`:
a fresh object per row, printing the result and the object afterwards.

    python3 tools/containers_check.py [--zy PATH] [--out DIR] [--only TEXT] [--list] [--each] [--rows N]
"""
import argparse
import os
import re
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aliasing_check as ac  # noqa: E402
import text_check as tc  # noqa: E402

ac.IMPORTS = "import math\nimport sys\nimport copy\nfrom collections import deque, Counter, OrderedDict, defaultdict\n"
tc.ROW_SIZE[0] = 4


def op(setup, call):
    code = f"a = {setup}; r = a.{call}"
    return f"!{code}; print({(setup + '.' + call)!r}, 'OK', repr(r), repr(a))"


def stm(code):
    """A statement row that prints its own label on success."""
    return f"!{code}; print({code!r}, 'OK')"


def ops(setup, calls):
    return [op(setup, c) for c in calls]


def table(label, exprs, pre=""):
    return tc.table(label, exprs, pre)


# ---- list ---------------------------------------------------------------------------------------

def lists():
    out = []
    L = "[1, 2, 3, 4, 5]"
    ex = ops(L, ["pop()", "pop(0)", "pop(-1)", "pop(2)", "pop(5)", "pop(-6)", "pop(1.0)", "pop('a')", "pop(True)", "pop(2**70)", "pop(1, 2)"])
    ex += ops("[]", ["pop()", "pop(0)", "remove(1)", "index(1)", "sort()", "reverse()", "clear()", "copy()", "count(1)"])
    ex += ops(L, ["insert(0, 9)", "insert(-1, 9)", "insert(100, 9)", "insert(-100, 9)", "insert(2, 9)", "insert(1.0, 9)", "insert('a', 9)", "insert(9)", "insert(2**70, 9)", "insert(-2**70, 9)", "insert(True, 9)"])
    ex += ops(L, ["remove(3)", "remove(9)", "remove(1.0)", "remove(True)", "remove([1])", "remove()"])
    ex += ops("[1, 2, 3, 1, 2, 3]", ["index(3)", "index(3, 3)", "index(3, 0, 2)", "index(3, -3)", "index(3, -100)", "index(3, 0, -1)", "index(1, 1, 3)", "index(9)", "index(3, 4, 2)", "index(3, 2**70)", "index(1.0)", "index(True)", "index(3, 'a')", "count(1)", "count(1.0)", "count(True)", "count(9)"])
    ex += ops(L, ["append(9)", "append()", "append(1, 2)", "extend([9, 8])", "extend((9,))", "extend('ab')", "extend(range(2))", "extend(1)", "extend({1: 2})", "extend(a)", "extend()", "reverse()", "clear()", "copy()", "sort()", "sort(reverse=True)", "sort(key=lambda x: -x)"])
    out += table("list:methods", ex)
    ex = ops("[3, 1, 2]", ["sort()", "sort(reverse=True)", "sort(key=lambda x: -x)", "sort(key=None)", "sort(key=str)", "sort(None)", "sort(reverse=1)", "sort(reverse='a')", "sort(cmp=None)", "sort(key=lambda x: 1 / 0)"])
    ex += ops("['b', 'A', 'a', 'B']", ["sort()", "sort(key=str.lower)", "sort(key=str.lower, reverse=True)", "sort(key=len)"])
    ex += ops("[(1, 'b'), (0, 'z'), (1, 'a'), (0, 'y')]", ["sort(key=lambda t: t[0])", "sort(key=lambda t: t[0], reverse=True)", "sort(reverse=True)", "sort()"])
    ex += ops("[3, 'a', 1]", ["sort()"])
    ex += ops("[1, 2.5, True, 0, -1.5, 2**70, float('inf')]", ["sort()", "sort(reverse=True)"])
    ex += ops("[float('nan'), 1, float('nan'), 0]", ["sort()"])
    ex += ops("[[2, 1], [1, 5], [1, 2], []]", ["sort()"])
    ex += ops("[None, None]", ["sort()"])
    ex += ops("[3, 1, 2]", ["sort(key=lambda x: (a.append(9), x)[1])"])
    ex += ["sorted([3, 1, 2], key=lambda x: -x, reverse=True)", "sorted('cab')", "sorted({3: 1, 1: 2})", "sorted([3, 1], reverse=True)", "sorted(1)", "sorted([1, 2], key=1)",
           "sorted([(1, 'b'), (1, 'a'), (0, 'c')])", "sorted([[1, 2], [1], [0, 5]])", "sorted(['b', 'a'], key=lambda s: s)", "sorted([1, 'a'])", "sorted([2, 1], 1)"]
    out += table("list:sort", ex)
    ex = ["!a = [0, 1, 2, 3, 4, 5]; a[1:3] = [9]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; a[1:3] = [7, 8, 9, 10]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; a[::2] = [7, 8, 9]; print(a)",
          "!a = [0, 1, 2, 3, 4, 5]; a[::2] = [7, 8]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; a[::-1] = [5, 4, 3, 2, 1, 0]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; a[::-2] = [7, 8, 9]; print(a)",
          "!a = [0, 1, 2, 3, 4, 5]; a[10:20] = [9]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; a[-100:2] = [9]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; a[4:2] = [9]; print(a)",
          "!a = [0, 1, 2, 3, 4, 5]; a[:] = []; print(a)", "!a = [0, 1, 2, 3, 4, 5]; a[:] = a; print(a)", "!a = [0, 1, 2, 3, 4, 5]; a[1:3] = 'xy'; print(a)", "!a = [0, 1, 2, 3, 4, 5]; a[1:3] = 5",
          "!a = [0, 1, 2, 3, 4, 5]; a[::0] = [1]", "!a = [0, 1, 2, 3, 4, 5]; a[1::2] = []", "!a = [0, 1, 2, 3, 4, 5]; a[1:1] = [7, 8]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; a[6:] = [7]; print(a)",
          "!a = [0, 1, 2, 3, 4, 5]; del a[1:3]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; del a[::2]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; del a[::-2]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; del a[-1]; print(a)",
          "!a = [0, 1, 2, 3, 4, 5]; del a[6]", "!a = [0, 1, 2, 3, 4, 5]; del a[-7]", "!a = [0, 1, 2, 3, 4, 5]; del a[:]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; del a[10:]; print(a)", "!a = [0, 1, 2, 3, 4, 5]; del a[::0]",
          "!a = [0, 1, 2, 3, 4, 5]; a[6] = 1", "!a = [0, 1, 2, 3, 4, 5]; a[-7] = 1", "!a = [0, 1, 2, 3, 4, 5]; a['x'] = 1", "!a = [0, 1, 2, 3, 4, 5]; a[1.0] = 1", "!a = [0, 1, 2, 3, 4, 5]; a[True] = 9; print(a)",
          "!a = [0, 1, 2, 3, 4, 5]; a[2**70] = 1", "!a = [0, 1, 2, 3, 4, 5]; print(a[2**70:], a[:2**70], a[-2**70:], a[::2**70])", "!a = [1, 2, 3]; a += a; print(a)", "!a = [1, 2, 3]; a *= 2; print(a)", "!a = [1, 2, 3]; a *= -1; print(a)",
          "!a = [1, 2, 3]; a += 'ab'; print(a)", "!a = [1, 2, 3]; a += 1", "!a = [1, 2, 3]; a = a + (1,)", "!a = [1, 2, 3]; b = a; b += [4]; print(a)", "!a = [1, 2, 3]; b = a; b = b + [4]; print(a)",
          "!a = [[1]] * 3; a[0].append(2); print(a)", "!a = [1, 2, 3]; a.append(a); print(a, len(a))", "!a = [1]; a.append(a); print(repr(a), str(a))", "!a = []; a.append(a); print(a == a, a)",
          "!a = [1, 2, 3]; print(a[10:], a[-10:2], a[::-1], a[1::-1], a[:0:-1], a[3:0:-1], a[-1:-4:-1], a[5:1:-1])", "!a = [1, 2, 3]; print(a[3], 1)", "!a = []; print(a[0])", "!a = [1]; print(a[-2])",
          "!a = [1, 2, 3]; print(a[1.5])", "!a = [1, 2, 3]; print(a[None])", "!a = [1, 2, 3]; print(a['a':])", "!a = [1, 2, 3]; print(a[::0])", "!a = [1, 2, 3]; print(a * 2.0)", "!a = [1, 2, 3]; print(a * 'a')",
          "!a = [1, 2, 3]; print(a + 1)", "!a = [1, 2, 3]; print(a * -3, 2 * a, a * 0)", "!a = [1, 2, 3]; print(a == (1, 2, 3), a == [1, 2, 3], a != [1, 2, 3], a == 1)", "!a = [1, 2, 3]; print(a < [1, 2, 4], a < [1, 2], a <= a, [] < [1])",
          "!a = [1, 2, 3]; print(a < (1, 2, 4))", "!a = [1, 2, 3]; print(a < 1)", "!a = [1, [2, [3]]]; b = copy.copy(a); c = copy.deepcopy(a); a[1][1].append(9); print(a, b, c)", "!a = [1, 2]; print(list(a) is a, a[:] is a, a.copy() is a)"]
    out += table("list:ops", ex)
    ex = ["!print(list(range(3)), list('ab'), list((1,)), list({1: 2}), list({1}), list(), list([]))", "!print(list(1))", "!print(list(1, 2))", "!print(list(None))", "!print(len([]), len([1] * 3), len(range(5)))",
          "!print(min([]))", "!print(max([], default=7))", "!print(min([3, 1, 2], key=lambda x: -x))", "!print(max(1, 2), max([1, 2]), max((1, 'a')))", "!print(sum([1, 2.5]), sum([[1], [2]], []), sum(['a'], ''))", "!print(sum(['a', 'b']))",
          "!print(1 in [1.0], True in [1], [1] in [[1]], [] in [[]], 'a' in ['a'], None in [None], float('nan') in [float('nan')])", "!x = float('nan'); print(x in [x], [x] == [x], [x].count(x), [x].index(x))", "!print([1, 2, 3].__len__(), [1].__contains__(1), [1, 2].__getitem__(1), list.__len__([1]))",
          "!print(reversed([1, 2, 3]), list(reversed([1, 2, 3])), list(reversed('ab')), list(reversed((1, 2))))", "!print(reversed(1))", "!print(list(enumerate('ab', 5)), list(zip([1, 2], 'ab', (3, 4))), list(zip()), list(zip([1], [])))", "!print(list(zip([1, 2], [3], strict=True)))",
          "!print(any([]), all([]), any([0, '', None]), all([1, 'a']), any(1))", "!print(sorted(set([3, 1])), tuple(sorted([2, 1])), list(map(str, [1, 2])), list(filter(None, [0, 1, '', 'a'])))", "!print([i for i in range(3) if i], [(i, j) for i in range(2) for j in range(2)])",
          "!a, *b = [1, 2, 3]; print(a, b)", "!a, *b, c = [1, 2]; print(a, b, c)", "!a, *b, c = [1]", "!a, b = [1, 2, 3]", "!a, b, c = [1, 2]", "!*a, = 'ab'; print(a)", "!a, b = {1: 'x', 2: 'y'}; print(a, b)", "!a, b = 'xy'; print(a, b)", "!a, b = 1"]
    out += table("list:misc", ex)
    return out


# ---- tuple --------------------------------------------------------------------------------------

def tuples():
    out = []
    ex = ["(1, 2, 3)[-1]", "(1, 2, 3)[3]", "(1, 2, 3)[1:]", "(1, 2, 3)[::-1]", "(1, 2, 3)[::2]", "(1, 2, 3)[5:]", "()[0]", "(1, 2, 3).index(2)", "(1, 2, 3).index(9)", "(1, 2, 3, 1).index(1, 1)", "(1, 2, 3, 1).index(1, 1, 3)", "(1, 2, 1).count(1)", "(1, 2, 1).count(1.0)",
          "(1, 2, 3).count()", "(1, 2) + (3,)", "(1, 2) + [3]", "(1, 2) * 2", "(1, 2) * 0", "(1, 2) * -1", "2 * (1, 2)", "(1,) * 2.0", "(1, 2) < (1, 3)", "(1, 2) < (1, 2, 0)", "(1, 2) < [1, 3]", "(1, 2) == [1, 2]", "(1, 2) == (1.0, 2)", "(1, 'a') < (1, 2)",
          "(1, 2) <= (1, 2)", "() < (1,)", "(float('nan'),) == (float('nan'),)", "tuple()", "tuple([1, 2])", "tuple('ab')", "tuple(1)", "tuple({1: 2})", "tuple(range(3))", "tuple(i for i in range(3))", "tuple((1, 2)) is (1, 2)", "hash((1, 2)) == hash((1, 2))", "hash((1, [2]))", "{(1, 2): 3}[(1, 2)]",
          "{(1, [2]): 3}", "{[1]: 2}", "{{1}: 2}", "{{1: 2}: 3}", "{1, [2]}", "{1, {2}}", "set([[1]])", "frozenset([[1]])", "hash([1])", "hash({1})", "hash({})", "hash(frozenset([1])) == hash(frozenset([1]))", "hash((1, 2.0)) == hash((1, 2))", "(1, 2, 3)[1.0]", "(1, 2, 3)['a']", "(1, 2, 3)[None]",
          "repr((1,))", "repr(())", "repr((1, 2))", "str((1, 'a'))", "repr(((1, 2), [3]))", "(1, 2).__len__()", "len((1, 2, 3))", "(1, 2)[True]", "(1, 2) in [(1, 2)]", "(1, 2) in ((1, 2), 3)", "1 in (1.0,)", "(1, (2, 3))[1][0]", "((1, 2), (3, 4)) < ((1, 2), (3, 5))", "((1, [2]),) == ((1, [2]),)",
          "min((3, 1, 2))", "max(((1, 2), (1, 3)))", "max((1, 'a'))", "sorted(((2, 'a'), (1, 'b'), (2, 'A')))", "sum((1, 2, 3))", "(1, 2, 3).__contains__(2)", "tuple.__len__((1,))", "(1, 2) + (3, 4) == (1, 2, 3, 4)", "((),) * 2", "(1, 2)[::0]", "(1, 2) + None", "divmod(*(7, 2))", "(*[1, 2], 3)", "(*'ab',)",
          "tuple(sorted({3: 1, 1: 2}))", "(1, 2).append(3)", "!a = (1, 2); a[0] = 3", "!a = (1, 2); del a[0]", "!a = (1, 2); a += (3,); print(a)", "!a = (1, [2]); a[1].append(3); print(a)", "!a = (1, [2]); a[1] += [3]", "!a = (1, 2); b = a; b += (3,); print(a, b)"]
    out += table("tuple", ex)
    return out


# ---- dict ---------------------------------------------------------------------------------------

def dicts():
    out = []
    D = "{'a': 1, 'b': 2}"
    ex = ops(D, ["setdefault('a', 9)", "setdefault('z', 9)", "setdefault('z')", "setdefault()", "setdefault([], 1)", "get('a')", "get('z')", "get('z', 0)", "get([])", "get()", "get('a', 1, 2)", "pop('a')", "pop('z')", "pop('z', 0)", "pop('z', None)", "pop()", "pop([], 1)",
                 "popitem()", "popitem(1)", "update(c=3)", "update({'z': 1}, c=3)", "update([('x', 1), ('y', 2)])", "update([('x', 1, 2)])", "update([('x',)])", "update(['ab'])", "update(['a'])", "update(1)", "update(None)", "update()", "update({}, {})", "update(zip('xy', [1, 2]))",
                 "update([[1, 2]])", "update('ab')", "update({1: 2}, a=0)", "update(a=5, **{'b': 6})", "update([('a', 9)], a=1)", "clear()", "copy()", "keys()", "values()", "items()", "fromkeys('ab')", "fromkeys('ab', 0)", "fromkeys([1, 2], [])", "fromkeys(1)", "fromkeys([[1]])", "fromkeys()", "__len__()", "__contains__('a')", "__getitem__('a')", "__getitem__('z')",
                 "__setitem__('z', 1)", "__delitem__('a')", "__delitem__('z')", "__iter__()", "__eq__({'b': 2, 'a': 1})", "__or__({'z': 1})", "__or__([])", "__ror__({'z': 1})", "__ior__({'z': 1})", "__ior__([('z', 1)])", "__ior__(1)", "__reversed__()"])
    ex += ["dict.fromkeys('ab', 0)", "dict.fromkeys(range(3))", "dict.fromkeys(['a', 'a'], 1)", "dict.fromkeys({'x': 1})", "dict(a=1, b=2)", "dict([('a', 1)])", "dict({'a': 1}, b=2)", "dict(zip('ab', [1, 2]))", "dict(1)", "dict([1])", "dict(['ab', 'cd'])", "dict(['abc'])", "dict([('a',)])", "dict(None)", "dict({}, {})", "dict(**{'a': 1})", "dict(**{1: 2})",
           "dict([(1, 2), (1, 3)])", "dict(a=1, **{'a': 2})", "dict({1: 2}.items())", "dict(iter([(1, 2)]))", "dict(OrderedDict(a=1))", "{**{'a': 1}, 'b': 2}", "{**{'a': 1}, **{'a': 2}}", "{**1}", "{**[]}", "{'a': 1, 'a': 2}", "{1: 'x', 1.0: 'y', True: 'z'}", "{True: 1, 1: 2, 1.0: 3}", "{0: 'a', False: 'b', 0.0: 'c', -0.0: 'd'}",
           "{1: 'a', 2**70: 'b', float(2**70): 'c'}", "{float('nan'): 1}", "{(1, 2): 1, (1.0, 2): 2}", "{'a': 1} | {'b': 2}", "{'a': 1} | {'a': 2}", "{'a': 1} | OrderedDict(b=2)", "{'a': 1} | [('b', 2)]", "{'a': 1} == OrderedDict(a=1)", "{'a': 1} == {'a': 1.0}", "{'a': 1} == {'a': True}", "{1: 1} == {True: 1}", "{} == []", "{} == set()", "{} != {}",
           "{'a': 1} < {'a': 2}", "{'a': 1} <= {'a': 1}", "{1: 2}[1.0]", "{1: 2}[True]", "{1: 2}[2]", "{1: 2}['a']", "{1: 2}[(1, 2)]", "{1: 2}[[]]", "{(1, 2): 3}[1, 2]", "{(1, 2): 3}[(1, 2)]", "{(1, 2): 3}[(1.0, 2.0)]", "{None: 1}[None]", "{1: 2}.get([])", "[] in {}", "[1] in {1: 2}", "{} in {1: 2}", "1.0 in {1: 2}", "True in {1: 2}", "'a' in {'a': 1}", "(1, 2) in {(1, 2): 3}",
           "len({1: 2, 1.0: 3})", "list({3: 1, 1: 2})", "sorted({3: 1, 1: 2}.items())", "max({1: 5, 2: 3}, key={1: 5, 2: 3}.get)", "sum({1: 5, 2: 3})", "min({})", "dict.keys", "{}.__class__.__name__", "bool({})", "bool({0: 0})", "str({'a': [1, {2: 3}]})", "repr({1: {2: {3: 4}}})", "{'a': 1}.items() == {'a': 1}.items()"]
    out += table("dict:methods", ex)
    ex = ["!d = {'a': 1}; d['b'] = d; print(d, len(d))", "!d = {}; d[0] = d; print(repr(d))", "!d = {'a': 1}; del d['a']; print(d)", "!d = {'a': 1}; del d['z']", "!d = {'a': 1}; d[[]] = 1", "!d = {'a': 1}; d[{}] = 1", "!d = {}; d[1] = 'a'; d[1.0] = 'b'; d[True] = 'c'; print(d, list(d))",
          "!d = {}; d[True] = 'a'; d[1] = 'b'; print(d, list(d))", "!d = {}; d[1.0] = 'a'; d[1] = 'b'; print(d, list(d))", "!d = {}; d[0] = 'a'; d[False] = 'b'; d[-0.0] = 'c'; print(d)", "!d = {1: 'a', 2: 'b'}; d[1] += 'x'; print(d)", "!d = {}; d['a'] += 1", "!d = {}; d.setdefault('l', []).append(1); print(d)",
          "!d = {1: 2}; d2 = d.copy(); d2[3] = 4; print(d, d2)", "!d = {1: [2]}; d2 = d.copy(); d2[1].append(3); d3 = copy.deepcopy(d); d3[1].append(4); print(d, d2, d3)", "!d = {'a': 1, 'b': 2}; d |= {'c': 3}; d |= [('d', 4)]; print(d)", "!d = {'a': 1}; d |= 5", "!d = {'a': 1}; e = d | {'a': 2}; print(d, e)",
          "!d = {'a': 1, 'b': 2}\nfor k in d:\n    d['c'] = 3", "!d = {'a': 1, 'b': 2}\nfor k in d:\n    del d[k]", "!d = {'a': 1, 'b': 2}\nfor k in d:\n    d[k] = 5\nprint(d)", "!d = {'a': 1, 'b': 2}\nfor k, v in d.items():\n    d.pop(k)", "!d = {'a': 1}\nprint(d.popitem(), d)\nprint(d.popitem())",
          "!d = {1: 'a', 2: 'b', 3: 'c'}; d.pop(1); d[1] = 'z'; print(list(d), d.popitem(), d)", "!d = {}; d.update({1: 2}); d.update(a=1); print(d)", "!d = {'x': 1}; print(d.get('x'), d.get('y'), d.pop('y', 5), d.setdefault('y', 7), d)", "!d = dict.fromkeys('abc'); print(d)", "!d = dict.fromkeys('ab', []); d['a'].append(1); print(d)",
          "!d = {'b': 1, 'a': 2}; print(sorted(d), list(d), list(d.values()), list(d.items()), list(reversed(d)), list(reversed(d.items())), list(reversed(d.values())))", "!print(reversed({}.keys()), list(reversed({1: 2}.values())))"]
    out += table("dict:ops", ex)
    ex = ["!d = {'a': 1, 'b': 2}; k = d.keys(); v = d.values(); i = d.items(); print(len(k), len(v), len(i), 'a' in k, 1 in v, ('a', 1) in i, ('a', 2) in i, 'z' in k, 3 in v, [] in k, ([], 1) in i)",
          "!d = {'a': 1, 'b': 2}; print(d.keys(), d.values(), d.items())", "!d = {'a': 1, 'b': 2}; print(repr(d.keys()), repr(d.values()), repr(d.items()))", "!d = {'a': 1, 'b': 2}; k = d.keys(); d['c'] = 3; print(k, len(k), list(k))",
          "!d = {'a': 1, 'b': 2}; print(d.keys() == {'a', 'b'}, d.keys() == ['a', 'b'], d.keys() == d.keys(), d.values() == d.values(), d.items() == {('a', 1), ('b', 2)}, d.keys() != {'a'})", "!d = {'a': 1, 'b': 2}; print(d.keys() & {'a', 'z'}, d.keys() | {'z'}, d.keys() - {'a'}, d.keys() ^ {'a', 'z'}, {'a', 'z'} & d.keys(), {'a'} | d.keys())",
          "!d = {'a': 1, 'b': 2}; print(d.keys() & ['a'], d.keys() | 'xy', d.keys() - ['a'], d.keys() ^ 'ab')", "!d = {'a': 1, 'b': 2}; print(d.items() & {('a', 1)}, d.items() | {('z', 0)}, d.items() - {('a', 1)}, d.items() ^ {('a', 1)})", "!d = {'a': 1, 'b': 2}; print(d.values() & {1})", "!d = {'a': 1, 'b': 2}; print(d.values() | {1})",
          "!d = {'a': 1, 'b': 2}; print(d.keys() <= {'a', 'b', 'c'}, d.keys() < {'a', 'b'}, d.keys() >= {'a'}, d.keys() > {'a', 'b'}, d.keys().isdisjoint(['z']), d.keys().isdisjoint('a'), d.items().isdisjoint([('a', 1)]))", "!d = {'a': 1, 'b': 2}; print(d.keys() <= ['a'])", "!d = {'a': 1, 'b': 2}; print(list(d.keys()), list(d.items()), list(d.values()), tuple(d.items())[0], dict(d.items()) == d)",
          "!d = {'a': 1, 'b': 2}; print(reversed(d.keys()).__class__.__name__, list(reversed(d.keys())), list(reversed(d.items())))", "!d = {'a': [1]}; print(d.values() == [[1]], list(d.values()) == [[1]], d.items() == d.items(), d.items() == [('a', [1])])", "!d = {[1]: 1}", "!print(d.keys())", "!d = {1: 2}; print(hash(d.keys()))", "!d = {1: 2}; print(d.keys().mapping, d.values().mapping)",
          "!d = {'a': 1}; print(type(d.keys()).__name__, type(d.values()).__name__, type(d.items()).__name__)", "!d = {'a': 1}; print(len(d.keys() & d.keys()), type(d.keys() & d.keys()).__name__, type(d.keys() | {1}).__name__)", "!d = {'a': 1}; ks = list(d.keys()); d['b'] = 2; print(ks, list(d))", "!d = {'a': 1, 'b': 2}; it = iter(d); next(it); d['c'] = 3; next(it)", "!d = {'a': 1, 'b': 2}; it = iter(d.items()); d.pop('b'); print(list(it))"]
    out += table("dict:views", ex)
    return out


# ---- set / frozenset ----------------------------------------------------------------------------

def sets():
    out = []
    S = "{1, 2, 3}"
    ex = ops(S, ["add(4)", "add(1)", "add([1])", "add()", "add(1.0)", "add(True)", "remove(1)", "remove(9)", "remove([1])", "remove()", "discard(1)", "discard(9)", "discard([1])", "pop()", "pop(1)", "clear()", "copy()", "update([4, 5])", "update('ab')", "update()", "update([1], [9], (7,))", "update(1)", "update({1: 2})", "update([[1]])",
                 "union([9])", "union()", "union([9], [8])", "union(1)", "union('ab')", "intersection([1, 5])", "intersection()", "intersection([1], [1, 2])", "intersection(1)", "difference([1])", "difference()", "difference([1], [2])", "symmetric_difference([1, 9])", "symmetric_difference()", "symmetric_difference([1], [2])",
                 "intersection_update([1, 9])", "intersection_update()", "intersection_update([1], [2])", "difference_update([1])", "difference_update()", "difference_update([1], [2])", "symmetric_difference_update([1, 9])", "issubset([1, 2, 3, 4])", "issubset([1])", "issubset(1)", "issuperset([1])", "issuperset([1, 9])", "isdisjoint([9])", "isdisjoint([1])", "isdisjoint(1)",
                 "isdisjoint()", "__contains__(1)", "__contains__([1])", "__len__()", "__and__({1})", "__and__([1])", "__or__({9})", "__or__(1)", "__sub__({1})", "__xor__({1, 9})", "__rand__({1})", "__iand__({1})", "__ior__({9})", "__ior__([9])", "__isub__({1})", "__ixor__({1, 9})", "__le__({1, 2, 3})", "__lt__({1, 2, 3})", "__ge__({1})", "__gt__({1})", "__eq__({1, 2, 3})", "__ne__({1})", "__eq__([1, 2, 3])"])
    ex += ["{1, 2} | {2, 3}", "{1, 2} & {2, 3}", "{1, 2} - {2, 3}", "{1, 2} ^ {2, 3}", "{1, 2} | frozenset([3])", "frozenset([3]) | {1, 2}", "{1, 2} & frozenset([2])", "frozenset([1, 2]) - {2}", "frozenset([1, 2]) ^ frozenset([2, 3])", "{1, 2} | [3]", "{1, 2} & [2]", "{1, 2} - [2]", "{1, 2} ^ [2]", "[3] | {1, 2}", "{1, 2} | (3,)", "{1} + {2}", "{1} * 2", "{1, 2} < {1, 2, 3}", "{1, 2} <= {1, 2}", "{1, 2} < {1, 2}", "{1, 2} > {1}", "{1, 2} >= {1, 2}",
           "{1, 2} < {3}", "{1, 2} > {3}", "{1, 2} == {2, 1}", "{1, 2} == frozenset([1, 2])", "frozenset([1, 2]) == {1, 2}", "{1, 2} == [1, 2]", "{1, 2} != {1}", "{1, 2} < [1, 2, 3]", "{1, 2} <= frozenset([1, 2, 3])", "frozenset([1]) <= {1, 2}", "{1} < 1", "{1.0, 1, True}", "{0, False, 0.0, -0.0}", "{1, 1.0} == {1}", "{(1, 2), (1.0, 2)}", "{float('nan'), float('nan')}", "len({float('nan'), float('nan')})",
           "set()", "set('aab') == {'a', 'b'}", "set([1, 2]) == {1, 2}", "set(1)", "set(None)", "set(1, 2)", "set({1: 2}) == {1}", "frozenset() == set()", "frozenset([1]) == frozenset([1.0])", "frozenset({1: 2})", "set(frozenset([1])) == {1}", "frozenset(frozenset([1])) == frozenset([1])", "type(frozenset([1]).copy()).__name__", "frozenset([1]).copy() is frozenset([1]).copy()", "frozenset([1]).add(2)", "frozenset([1]).update([2])",
           "frozenset([1]).union([2]) == frozenset([1, 2])", "type(frozenset([1]).union([2])).__name__", "type({1} | frozenset([2])).__name__", "type(frozenset([1]) | {2}).__name__", "type(frozenset([1]) & {1}).__name__", "type(frozenset([1]).intersection({1})).__name__", "type(frozenset([1]).difference({2})).__name__", "{1, 2}.__hash__", "hash(frozenset([1, 2])) == hash(frozenset([2, 1]))", "hash(frozenset()) == hash(frozenset())", "{frozenset([1]): 2}[frozenset([1])]", "{frozenset([1]), frozenset([1])}", "{{1}}", "{frozenset([1]): 1}[{1}]", "{1} in {frozenset([1])}", "frozenset([1]) in {frozenset([1])}", "{1, 2} in [{1, 2}]", "{1, 2} == {1, 2}.copy()", "{1, 2} is {1, 2}.copy()",
           "min({3, 1, 2})", "max({3, 1, 2})", "sum({1, 2, 3})", "sorted({3, 1, 2})", "sorted({3, 1, 2}, reverse=True)", "list({5})", "tuple({5})", "len({1, 1, 1})", "any({0})", "all({0})", "bool(set())", "bool({0})", "repr(set())", "repr(frozenset())", "repr({1})", "repr(frozenset({1}))", "str({'a'})", "repr(frozenset([frozenset([1])]))", "repr({(1, 2)})", "{1, 2}.isdisjoint(frozenset([3]))", "{1, 2}.issubset(frozenset([1, 2, 3]))", "{1, 2} <= {1, 2, 3}.copy()"]
    out += table("set:methods", ex)
    ex = ["!s = {1, 2}; s |= {3}; s &= {1, 3}; s -= {1}; s ^= {9}; print(sorted(s))", "!s = {1}; s |= [2]", "!s = {1}; s &= [1]", "!s = {1}; s -= [1]", "!s = {1}; s ^= [1]", "!s = {1}; t = s; t |= {2}; print(s)", "!s = frozenset([1]); t = s; t |= {2}; print(s, t, type(t).__name__)", "!s = frozenset([1]); t = s; t &= {1}; print(s, t, type(t).__name__)",
          "!s = {1}; t = frozenset([2]); s |= t; print(sorted(s), type(s).__name__)", "!s = {1, 2, 3}\nfor x in s:\n    s.add(x + 10)", "!s = {1, 2, 3}\nfor x in s:\n    s.remove(x)", "!s = {1, 2}; s.add(s)", "!s = {1, 2}; s.add(frozenset(s)); print(len(s))", "!s = {1, 2, 3}; s.difference_update(s); print(s)", "!s = {1, 2, 3}; s.symmetric_difference_update(s); print(s)", "!s = {1, 2, 3}; s.intersection_update(s); print(s)", "!s = {1, 2, 3}; s.update(s); print(s)",
          "!s = {1, 2, 3}; s -= s; print(s)", "!s = {1, 2, 3}; s ^= s; print(s)", "!s = {1, 2, 3}; s.add(2.0); s.add(True); print(sorted(s), len(s))", "!s = set(); s.add(1.0); s.add(1); print(s, [type(x).__name__ for x in s])", "!s = set(); s.add(True); s.add(1); print(s, [type(x).__name__ for x in s])", "!s = {1, 2}; print(s.pop() in (1, 2), len(s))", "!s = set(); print(s.pop())",
          "!print(sorted({3, 1, 2} | {5}), sorted({3, 1, 2} & {3, 2}), sorted({3, 1, 2} - {3}), sorted({3, 1, 2} ^ {3, 9}))", "!print({1, 2, 3} - {1} - {2}, {1, 2} | {3} & {3}, ({1, 2} | {3}) & {3}, {1} ^ {1} ^ {1})", "!print(frozenset('abc') > frozenset('ab'), frozenset('abc') >= frozenset('abc'), set('ab') < frozenset('abc'))", "!print(set('abc').union('de', 'f') == set('abcdef'), set('abc').intersection('bcd', 'cde'), set('abc').difference('a', 'b'))",
          "!print({1, 2} == {2.0, 1.0}, {1, 2} == {True, 2}, {1, 'a'} == {'a', 1}, {(1, 2)} == {(1.0, 2.0)})"]
    out += table("set:ops", ex)
    return out


# ---- collections ---------------------------------------------------------------------------------

def collections_():
    out = []
    Q = "deque([1, 2, 3, 4, 5])"
    ex = ops(Q, ["append(6)", "appendleft(0)", "pop()", "popleft()", "extend([6, 7])", "extendleft([0, -1])", "extendleft('ab')", "extend(1)", "extend(a)", "extendleft(a)", "rotate()", "rotate(2)", "rotate(-2)", "rotate(7)", "rotate(-7)", "rotate(0)", "rotate(1.5)", "rotate('a')", "rotate(2**70)", "reverse()", "clear()", "copy()", "count(1)", "count(9)", "index(3)", "index(3, 3)", "index(3, 0, 2)", "index(9)", "index(3, -3)",
                 "insert(0, 9)", "insert(2, 9)", "insert(-1, 9)", "insert(100, 9)", "insert(-100, 9)", "remove(3)", "remove(9)", "__len__()", "__getitem__(0)", "__getitem__(-1)", "__getitem__(5)", "__getitem__(-6)", "__getitem__(slice(1, 2))", "__setitem__(0, 9)", "__setitem__(5, 9)", "__delitem__(0)", "__delitem__(5)", "__contains__(3)", "__iadd__([9])", "__add__(deque([9]))", "__add__([9])", "__mul__(2)", "__imul__(2)", "__eq__(deque([1, 2, 3, 4, 5]))", "__eq__([1, 2, 3, 4, 5])", "__lt__(deque([2]))", "__lt__([2])", "maxlen"])
    ex += ops("deque()", ["pop()", "popleft()", "rotate(3)", "remove(1)", "index(1)", "reverse()", "count(1)"])
    ex += ops("deque([1, 2, 3], maxlen=3)", ["append(4)", "appendleft(0)", "extend([4, 5])", "extendleft([0, -1])", "insert(0, 9)", "insert(1, 9)", "pop()", "rotate(1)", "copy()", "__iadd__([9])", "__mul__(2)", "__imul__(2)", "maxlen", "extend(a)", "clear()"])
    ex += ops("deque([1, 2, 3], 2)", ["append(4)"])
    ex += ops("deque([1, 2, 3], maxlen=0)", ["append(4)", "appendleft(4)", "extend([1, 2])", "__len__()"])
    ex += ["deque(maxlen=-1)", "deque(maxlen='a')", "deque(maxlen=None)", "deque([1], maxlen=None).maxlen", "deque(5)", "deque([1, 2], 1, 2)", "deque('ab')", "deque({1: 2})", "deque(range(3)) == deque([0, 1, 2])", "deque([1]) == [1]", "list(deque([1, 2])[0:1])", "deque([1, 2, 3])[1:]", "repr(deque())", "repr(deque([1, 2], maxlen=5))", "str(deque('ab'))", "repr(deque([deque([1])]))", "len(deque(maxlen=2))", "bool(deque())", "bool(deque([0]))", "deque([1, 2]) < deque([1, 3])", "deque([1, 2]) + deque([3])", "deque([1, 2]) * 2",
           "sorted(deque([3, 1, 2]))", "list(reversed(deque([1, 2, 3])))", "max(deque([1, 5, 2]))", "sum(deque([1, 2]))", "3 in deque([1, 2, 3])", "hash(deque())", "copy.copy(deque([1, 2])) == deque([1, 2])", "copy.deepcopy(deque([[1]]))", "deque([1, 2, 3], maxlen=2)", "deque([1, 2, 3], maxlen=2) == deque([2, 3])", "deque([1, 2, 3], maxlen=2).maxlen", "deque([1, 2, 3], maxlen=2).copy().maxlen", "deque([1, 2, 3]).copy() is not None"]
    out += table("deque", ex)
    C = "Counter('abracadabra')"
    ex = ["Counter('abracadabra')", "Counter('abracadabra').most_common()", "Counter('abracadabra').most_common(2)", "Counter('abracadabra').most_common(0)", "Counter('abracadabra').most_common(-1)", "Counter('abracadabra').most_common(100)", "Counter('abracadabra').most_common('a')", "Counter('abracadabra').most_common(None)", "Counter('aabb').most_common()", "Counter('bbaa').most_common()", "Counter('abc').most_common(2)", "Counter(a=3, b=1).most_common()",
          "sorted(Counter('abracadabra').elements())", "''.join(sorted(Counter(a=2, b=0, c=-1).elements()))", "list(Counter().elements())", "Counter(a=1.5).elements()", "list(Counter(a=1.5).elements())", "Counter('abc')['z']", "Counter('abc').get('z')", "Counter({'a': 1, 'b': 2})", "Counter([('a', 1)])", "Counter(1)", "Counter([[1]])", "Counter('a', 'b')", "Counter({'a': 1}, b=2)", "Counter(None)", "Counter(a=1, b=2).total()", "Counter(a=1, b=-2).total()", "Counter(a=1.5, b=2).total()", "Counter().total()",
          "Counter(a=3, b=1) + Counter(a=1, c=2)", "Counter(a=3, b=1) - Counter(a=1, c=2)", "Counter(a=3, b=1) & Counter(a=1, c=2)", "Counter(a=3, b=1) | Counter(a=1, c=2)", "Counter(a=1) + Counter(a=-1)", "Counter(a=-1) + Counter(b=1)", "Counter(a=1) - Counter(a=2)", "+Counter(a=1, b=-1)", "-Counter(a=1, b=-1)", "Counter(a=1) + {'a': 1}", "Counter(a=1) == Counter(a=1)", "Counter(a=1) == {'a': 1}", "Counter(a=1) == Counter(a=1, b=0)", "Counter(a=1, b=0) == Counter(a=1)",
          "Counter(a=1) <= Counter(a=1, b=1)", "Counter(a=1) < Counter(a=1)", "Counter(a=2) >= Counter(a=1)", "Counter(a=1) > Counter(b=1)", "Counter(a=1, b=0) <= Counter(a=1)", "Counter(a=1) <= {'a': 1}", "Counter(a=1) | Counter(a=-1)", "Counter(a=1) & Counter(a=-1)", "Counter(a=0, b=1)", "repr(Counter())", "repr(Counter(a=1, b=2))", "repr(Counter('aab'))", "str(Counter('ba'))", "Counter(a=1).copy()", "type(Counter(a=1).copy()).__name__", "isinstance(Counter(), dict)",
          "!c = Counter('aab'); c.update('abc'); print(c)", "!c = Counter('aab'); c.update({'a': 5}); print(c)", "!c = Counter('aab'); c.update(a=1); print(c)", "!c = Counter('aab'); c.update(Counter('a')); print(c)", "!c = Counter('aab'); c.subtract('abc'); print(c)", "!c = Counter('aab'); c.subtract({'a': 5}); print(c)", "!c = Counter('aab'); c.subtract(Counter('b')); print(c)", "!c = Counter('aab'); c.subtract(1)", "!c = Counter('aab'); c.update(1)", "!c = Counter('aab'); c.update([1, 1]); print(c)",
          "!c = Counter('aab'); c['z'] += 2; c['a'] -= 5; print(c, c.most_common())", "!c = Counter('aab'); del c['a']; del c['z']; print(c)", "!c = Counter('aab'); c['z']; print(c, 'z' in c)", "!c = Counter('aab'); print(c.pop('a'), c.pop('z', 0), c.popitem(), c)", "!c = Counter('aab'); c['a'] = 0; print(c, list(c), c.total(), +c, len(c), len(+c))", "!c = Counter('aab'); c |= Counter(b=5); c &= Counter(a=1, b=9); c += Counter(a=1); c -= Counter(a=5); print(c)", "!c = Counter('aab'); c.setdefault('q'); print(c)", "!c = Counter(); c.fromkeys('ab')",
          "!c = Counter('aab'); print(c.items(), c.keys(), c.values(), sum(c.values()), sorted(c.items()), dict(c))", "!c = Counter(['x'] * 3 + ['y'] * 3 + ['z']); print(c.most_common(2), c.most_common()[0])", "!print(sorted(Counter('aab')), max(Counter('aab')), max(Counter('aab'), key=Counter('aab').get))"]
    out += table("counter", ex)
    ex = ["defaultdict(list)", "defaultdict(int)", "defaultdict(None)", "defaultdict(1)", "defaultdict()", "defaultdict(list, {1: [2]})", "defaultdict(list, a=1)", "defaultdict(list, [('a', 1)])", "defaultdict(list, 1)", "defaultdict(list)[1]", "defaultdict(None)[1]", "defaultdict(int).get(1)", "defaultdict(int).pop(1)", "defaultdict(int).pop(1, 5)", "defaultdict(int).setdefault(1)", "defaultdict(lambda: 7)[1]", "defaultdict(lambda: 1 / 0)[1]", "defaultdict(int).default_factory", "defaultdict(int).__missing__(1)",
          "defaultdict(None).__missing__(1)", "defaultdict(list).copy()", "type(defaultdict(list).copy()).__name__", "copy.copy(defaultdict(list)).default_factory", "copy.deepcopy(defaultdict(list, {1: [2]}))", "repr(defaultdict(int))", "repr(defaultdict(list, {1: [2]}))", "repr(defaultdict(None))", "str(defaultdict(int, a=1))", "defaultdict(int, a=1) == {'a': 1}", "defaultdict(int) == defaultdict(list)", "defaultdict(int, a=1) | {'b': 2}", "type(defaultdict(int) | {'b': 2}).__name__", "isinstance(defaultdict(), dict)",
          "!d = defaultdict(list); d['a'].append(1); d['b']; print(d, len(d), 'c' in d, d.get('c'))", "!d = defaultdict(int); d['a'] += 1; d['b'] -= 1; print(d)", "!d = defaultdict(set); d['a'].add(1); print(d)", "!d = defaultdict(lambda: defaultdict(int)); d['a']['b'] += 1; print(d)", "!d = defaultdict(int); print(d[1], d[2], list(d), d.keys())", "!d = defaultdict(int); d.default_factory = None; d[1]", "!d = defaultdict(); d.default_factory = list; print(d[1])", "!d = defaultdict(int); print(d.update({1: 2}), d, d[3], d)",
          "!d = defaultdict(list)\nfor k, v in [('a', 1), ('b', 2), ('a', 3)]:\n    d[k].append(v)\nprint(d, dict(d), sorted(d.items()))", "!d = defaultdict(int)\nfor c in 'hello':\n    d[c] += 1\nprint(sorted(d.items()))", "!class M(dict):\n    def __missing__(self, k):\n        return k * 2\nm = M(); print(m[3], m.get(3), 3 in m, len(m))", "!class M(dict):\n    def __missing__(self, k):\n        self[k] = [k]\n        return self[k]\nm = M(); m[1].append(2); print(m)", "!class M(dict):\n    pass\nm = M(a=1); print(m, m['a'], m.get('b'), type(m).__name__, isinstance(m, dict))", "!class M(dict):\n    def __missing__(self, k):\n        raise KeyError('custom')\nm = M(); m[1]"]
    out += table("defaultdict", ex)
    ex = ["OrderedDict()", "OrderedDict(a=1, b=2)", "OrderedDict([('a', 1), ('b', 2)])", "OrderedDict({'a': 1})", "OrderedDict(1)", "OrderedDict([1])", "repr(OrderedDict())", "repr(OrderedDict(a=1, b=2))", "repr(OrderedDict([(1, 2)]))", "str(OrderedDict(a=1))", "list(OrderedDict(a=1, b=2))", "list(OrderedDict(a=1, b=2).items())", "list(reversed(OrderedDict(a=1, b=2)))", "list(reversed(OrderedDict(a=1, b=2).items()))", "list(reversed(OrderedDict(a=1, b=2).values()))",
          "OrderedDict(a=1, b=2) == OrderedDict(b=2, a=1)", "OrderedDict(a=1, b=2) == {'b': 2, 'a': 1}", "{'b': 2, 'a': 1} == OrderedDict(a=1, b=2)", "OrderedDict(a=1, b=2) == OrderedDict(a=1, b=2)", "OrderedDict(a=1) != OrderedDict(a=1)", "OrderedDict(a=1, b=2) == [('a', 1), ('b', 2)]", "OrderedDict.fromkeys('ab')", "OrderedDict.fromkeys('ab', 0)", "OrderedDict(a=1) | {'b': 2}", "type(OrderedDict(a=1) | {'b': 2}).__name__", "{'b': 2} | OrderedDict(a=1)", "type({'b': 2} | OrderedDict(a=1)).__name__", "OrderedDict(a=1).copy()", "type(OrderedDict(a=1).copy()).__name__", "isinstance(OrderedDict(), dict)",
          "!d = OrderedDict.fromkeys('abc'); d.move_to_end('a'); print(list(d))", "!d = OrderedDict.fromkeys('abc'); d.move_to_end('c'); print(list(d))", "!d = OrderedDict.fromkeys('abc'); d.move_to_end('c', last=False); print(list(d))", "!d = OrderedDict.fromkeys('abc'); d.move_to_end('b', False); print(list(d))", "!d = OrderedDict.fromkeys('abc'); d.move_to_end('z')", "!d = OrderedDict.fromkeys('abc'); d.move_to_end()", "!d = OrderedDict.fromkeys('abc'); print(d.popitem(), d.popitem(last=False), d.popitem(False), d)", "!d = OrderedDict(); d.popitem()", "!d = OrderedDict.fromkeys('abc'); print(d.popitem(last=1), d.popitem(last=0), list(d))", "!d = OrderedDict.fromkeys('abc'); print(d.pop('a'), d.pop('z', 0), list(d))", "!d = OrderedDict.fromkeys('abc'); d.pop('z')",
          "!d = OrderedDict(a=1); d['b'] = 2; d['a'] = 3; print(list(d.items()))", "!d = OrderedDict(a=1, b=2); del d['a']; d['a'] = 5; print(list(d.items()))", "!d = OrderedDict(a=1, b=2); d.update(c=3, a=0); print(list(d.items()))", "!d = OrderedDict(a=1, b=2); d |= {'c': 3}; print(list(d.items()))", "!d = OrderedDict(a=1, b=2); print(d.keys(), d.values(), d.items())", "!d = OrderedDict(a=1, b=2); print(d.setdefault('c', 3), d.get('z'), list(d))", "!d = OrderedDict(a=1); d['b'] = d; print(d)", "!d = OrderedDict(a=1, b=2); e = copy.deepcopy(d); e['a'] = 9; print(d, e)", "!d = OrderedDict(a=1, b=2); print(d.__reduce__()[0].__name__, list(d.__reduce__()[1]), d.__reduce__()[2] if len(d.__reduce__()) > 2 else None)",
          "!d = OrderedDict(a=1, b=2); d.clear(); print(d, len(d))", "!print(dict(OrderedDict(a=1, b=2)), list(OrderedDict(b=1, a=2).keys()), sorted(OrderedDict(b=1, a=2).items()))"]
    out += table("ordereddict", ex)
    return out


def nested():
    out = []
    ex = ["[1, [2, 3]] == [1, [2, 3]]", "[1, [2, 3]] < [1, [2, 4]]", "[1, [2, 3]] < [1, (2, 4)]", "[1, (2, 3)] == [1, (2, 3)]", "[[1, 2], [3]] < [[1, 2], [3, 0]]", "[(1, 2), (3,)] < [(1, 2), (3, 0)]", "[[]] < [[0]]", "[[], []] == [[], []]", "[None] == [None]", "[None] < [None]", "[1, None] < [1, 2]", "[1, 'a'] < [1, 2]", "[1, 2] < [1, 'a']", "[1, 1] < [1, 'a']",
          "[1] == [True]", "[1] == [1.0]", "[0] == [False]", "[[1]] == [[True]]", "(1, [2]) == (1, [2])", "(1, [2]) < (1, [3])", "({1: 2}, 3) == ({1: 2}, 3)", "({1: 2}, 3) < ({1: 3}, 3)", "[{1: 2}] == [{1: 2}]", "[{1: 2}] < [{1: 3}]", "[{1}] < [{1, 2}]", "[{1}] == [frozenset([1])]", "{1: [2]} == {1: [2]}", "{1: [2]} == {1: (2,)}", "{1: {2: 3}} == {1: {2: 3}}",
          "[float('nan')] == [float('nan')]", "(float('nan'),) < (float('nan'),)", "[1, 2, 3] == (1, 2, 3)", "[] == ()", "[] == {}", "[] == ''", "() == ''", "{} == ()", "set() == frozenset()", "set() == []", "[] != []", "[1] <= [1]", "[1] >= [1, 2]", "[[1], [2]] > [[1]]", "max([[1, 2], [1, 3], [0, 9]])", "min([(1, 'b'), (1, 'a')])", "sorted([[2], [1, 5], [1], []])", "sorted([(1, [2]), (1, [1])])", "sorted([(2, 'a'), (1, 'z'), (2, 'A')], reverse=True)",
          "sorted([[1, 'a'], [1, 2]])", "sorted([(1, None), (1, 2)])", "sorted([None, 1])", "sorted([{1}, {2}])", "sorted([{1: 2}, {1: 3}])", "sorted([{1}, {1, 2}])", "sorted([frozenset([2]), frozenset([1])])", "sorted([[1], (1,)])", "sorted(['b', 1])", "sorted([1, 1.5, True, 0, False])", "sorted([3, 2, 1], key=lambda x: str(x))", "sorted(['b', 'a', 'B', 'A'])", "sorted([(-1, 'a'), (-1, 'b')], key=lambda t: t[0])",
          "sorted([('b', 1), ('a', 1), ('c', 0)], key=lambda t: t[1])", "sorted([('b', 1), ('a', 1), ('c', 0)], key=lambda t: -t[1])", "sorted([('b', 1), ('a', 1), ('c', 0)], key=lambda t: t[1], reverse=True)", "sorted(range(5), key=lambda x: x % 2)", "sorted(range(5), key=lambda x: x % 2, reverse=True)", "sorted(['aa', 'b', 'cc', 'd'], key=len)", "sorted(['aa', 'b', 'cc', 'd'], key=len, reverse=True)", "sorted([1, 2, 3], key=lambda x: 0)", "sorted([1, 2, 3], key=lambda x: 0, reverse=True)",
          "!a = [1]; a.append(a); print(a, a == a, str(a))", "!a = [1]; a.append(a); print(repr(a), len(a), a[1] is a, a[1][1][0])", "!a = [1]; a.append(a); b = [1]; b.append(b); print(a == b)", "!a = [1]; a.append(a); print(a < a)", "!a = [1]; a.append(a); hash(a)", "!a = [1]; a.append(a); b = copy.copy(a); print(b, b[1] is a)", "!a = [1]; a.append(a); b = copy.deepcopy(a); print(b, b[1] is b)", "!a = {}; a['x'] = a; print(a, repr(a))", "!a = {}; a['x'] = a; b = copy.deepcopy(a); print(b['x'] is b)",
          "!a = []; b = [a]; a.append(b); print(a, b)", "!a = []; a.append((a,)); print(a)", "!a = {1}; print(repr([a, {2: a}]))", "!a = [1, 2]; t = (a, a); a.append(3); print(t, t[0] is t[1])", "!a = [[0] * 2] * 2; a[0][0] = 1; print(a)", "!a = [[0] * 2 for _ in range(2)]; a[0][0] = 1; print(a)", "!a = [1, [2]]; b = a[:]; b[1].append(3); b[0] = 9; print(a, b)", "!a = [1, [2]]; b = list(a); b[1].append(3); print(a, b)", "!a = [1, [2]]; b = a.copy(); b[1].append(3); print(a, b)", "!a = [1, [2]]; b = copy.copy(a); b[1].append(3); print(a, b)",
          "!a = [1, [2]]; b = copy.deepcopy(a); b[1].append(3); print(a, b)", "!a = (1, [2]); b = copy.copy(a); c = copy.deepcopy(a); print(a is b, a is c, a[1] is c[1])", "!a = (1, 2); print(copy.copy(a) is a, copy.deepcopy(a) is a, tuple(a) is a, a[:] is a)", "!a = [1, 2]; print(copy.copy(a) is a, a[:] is a, a * 1 is a, list(a) is a)", "!a = {'k': [1]}; b = dict(a); c = {**a}; d = a.copy(); e = copy.deepcopy(a); a['k'].append(2); print(b, c, d, e)", "!a = {1, 2}; b = copy.copy(a); c = copy.deepcopy(a); b.add(3); print(a, b, c)",
          "!a = frozenset([1]); print(copy.copy(a) is a, copy.deepcopy(a) is a, frozenset(a) is a, a.copy() is a)", "!a = deque([[1]]); b = copy.copy(a); c = copy.deepcopy(a); a[0].append(2); print(a, b, c)", "!a = Counter('aab'); b = copy.copy(a); c = copy.deepcopy(a); b['a'] = 0; print(a, b, c)", "!class P:\n    def __init__(self):\n        self.l = [1]\np = P(); q = copy.copy(p); r = copy.deepcopy(p); p.l.append(2); print(q.l, r.l, q is p)"]
    out += table("nested", ex)
    ex = ["!print(list(map(len, [[], [1], (1, 2), {1}, {}, 'ab', range(3), b'x', deque([1])])))", "!print(len(5))", "!print(len(None))", "!print(len(Counter('aab')), len(defaultdict(list, a=1)), len(OrderedDict(a=1)))", "!print(list(range(10))[::3], list(range(10))[-3:], list(range(10))[::-3], list(range(10))[8:2:-2], list(range(5, 0, -2)), range(10)[2], range(10)[-1], range(10)[2:5], range(10)[::2], len(range(0, 10, 3)), range(3) == range(3), range(0) == range(5, 5))",
          "!print(range(5)[10])", "!print(range(1, 10, 2).index(5), range(1, 10, 2).count(5), 5 in range(1, 10, 2), 4 in range(1, 10, 2), 5.0 in range(10), True in range(2), range(1, 10, 2).index(4))", "!print(range(1, 5), range(0, 5), range(5, 0, -1), repr(range(3)), str(range(1, 2)), range(2**70, 2**70 + 2), len(range(2**70)), range(0, 2**70, 2**69)[1])", "!print(range(0))", "!print(range(1, 2, 0))", "!print(range(1.5))", "!print(range('a'))", "!print(range(1, 2, 3, 4))",
          "!print(list(range(2**65, 2**65 + 2)), sum(range(101)), max(range(5)), reversed(range(3)), list(reversed(range(3))))", "!print(enumerate([1]), list(enumerate([])), dict(enumerate('ab')), list(enumerate('ab', start=-1)), list(enumerate('ab', 2**70)))", "!print(list(zip(*[(1, 'a'), (2, 'b')])), list(zip(range(3), 'ab')), dict(zip('ab', range(5))), list(zip('ab', 'cd', strict=True)))", "!print(list(map(None, [1])))", "!print(list(map(lambda a, b: a + b, [1, 2], [10, 20, 30])), list(map(str, ())), list(filter(lambda x: x > 1, [1, 2, 3])), list(filter(None, [0, 1, [], [0]])))",
          "!it = iter([1, 2]); print(next(it), next(it), next(it, 'done'))", "!it = iter([1]); next(it); next(it)", "!print(next(iter([])))", "!print(next(1))", "!print(iter(1))", "!print(list(iter(lambda: 0, 0)), list(iter(iter([1, 2]))))", "!print(sorted([3, 1, 2], reverse=True), list(reversed(sorted([3, 1]))), min(1, 2, key=lambda x: -x), max('abc', key=ord), max([], default=None), min([5], default=0))", "!print(max())", "!print(max(1))", "!print(min(1, 2, 3, key=None))", "!print(max([1, 2], default=0, key=lambda x: -x))", "!print(max(a=1))", "!print(sum([], 5), sum([1, 2], 10), sum([0.1] * 10), sum([1, 2.0]), sum([True, True]), sum([[1], [2]], []), sum([(1,), (2,)], ()))",
          "!print(sum(['a']))", "!print(sum([1], 'a'))", "!print(sum(1))", "!print(any(x > 2 for x in [1, 2, 3]), all(x > 0 for x in []), all([1, 0]), any(iter([0, 1])))", "!print(list(range(3)) + list(range(2)), [1, 2] * 2 + [3], [*range(2), *'ab', *(1,), *{9: 0}])", "!print(sorted({'b': 1, 'a': 2}.items(), key=lambda kv: kv[1]), sorted({'b': 1, 'a': 2}, key={'b': 1, 'a': 2}.get), dict(sorted({'b': 1, 'a': 2}.items())))"]
    out += table("builtins", ex)
    return out


def build_error(blocks, zy, out, tag):
    """First line of the build error of these blocks as one program, or None when they build."""
    src, _ = ac.assemble(blocks)
    path = os.path.join(out, tag + ".py")
    with open(path, "w") as f:
        f.write(src)
    zo, ze, zrc = ac.run(["flock", "-o", "/tmp/zython-qc.lock", zy, "run", path], out, 900)
    text = ze + zo
    if zrc != 0 and "error:" in text and ("Zython generated code" in text or "zig build failed" in text or "error: " in text.splitlines()[0]):
        notes = [l.strip() for l in text.splitlines() if l.startswith("note: zig:") or l.startswith("error:")]
        return (notes[0] if notes else text.strip().splitlines()[0])[:160]
    return None


def prefilter(progs, zy, out):
    """Drop, by halving, the blocks that make a program not build (the Zig error of some programs has no line to map)."""
    kept = []
    for name, blocks in progs:
        bad = []

        def find(bs):
            err = build_error(bs, zy, out, name + "_bisect")
            if err is None:
                return bs
            if len(bs) == 1:
                bad.append((bs[0][0], err))
                return []
            mid = len(bs) // 2
            return find(bs[:mid]) + find(bs[mid:])
        good = find(blocks)
        reasons = {}
        for label, why in bad:
            reasons.setdefault(why, []).append(label)
        for why, labels in sorted(reasons.items(), key=lambda kv: -len(kv[1])):
            print(f"BUILD {name}: {len(labels)} blocks do not compile: {why}\n      e.g. {', '.join(labels[:4])}")
        kept.append((name, good))
    return kept


def drop_escapes(progs, zy, out):
    """A row whose exception no handler catches ends the program: drop the block the traceback names, run again."""
    kept = []
    for name, blocks in progs:
        dropped = {}
        for _ in range(len(blocks)):
            src, spans = ac.assemble(blocks)
            path = os.path.join(out, name + "_escape.py")
            with open(path, "w") as f:
                f.write(src)
            zo, ze, zrc = ac.run(["flock", "-o", "/tmp/zython-qc.lock", zy, "run", path], out, 900)
            if zrc == 0:
                break
            lines = [int(m) for m in re.findall(r'File "[^"]*%s", line (\d+)' % re.escape(name + "_escape.py"), ze)]
            hit = [sp for sp in spans if lines and sp[0] <= lines[-1] <= sp[1]]
            if not hit:
                print(f"ESCAPE {name}: exit {zrc} without a line: {(ze.strip().splitlines() or ['?'])[-1][:160]}")
                break
            why = (ze.strip().splitlines() or ["?"])[-1][:160]
            dropped.setdefault(why, []).append(hit[0][2])
            blocks = [b for b in blocks if b[0] != hit[0][2]]
        for why, labels in sorted(dropped.items(), key=lambda kv: -len(kv[1])):
            print(f"ESCAPE {name}: {len(labels)} blocks end the program with an exception no handler catches: {why}\n      e.g. {', '.join(labels[:4])}")
        kept.append((name, blocks))
    return kept


def programs():
    return [(name, fn()) for name, fn in (("lists", lists), ("tuples", tuples), ("dicts", dicts), ("sets", sets), ("collections", collections_), ("nested", nested))]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zy", default=os.path.join(ac.ROOT, "zig-out", "bin", "zy"))
    ap.add_argument("--out")
    ap.add_argument("--only", default="")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--each", action="store_true", help="every scenario as a program of its own (slow; names the scenario that differs)")
    ap.add_argument("--rows", type=int, default=4, help="rows per scenario (1 names the exact row)")
    ap.add_argument("--no-bisect", action="store_true", help="do not look for the blocks that do not build by halving first")
    a = ap.parse_args()
    tc.ROW_SIZE[0] = a.rows
    progs = [p for p in programs() if a.only in p[0]]
    if a.each:
        progs = [(re.sub(r"\W", "_", label), [(label, code)]) for _, blocks in progs for label, code in blocks]
    if a.list:
        for n, b in progs:
            print(n, len(b))
        return
    out = a.out or tempfile.mkdtemp(prefix="containers_")
    os.makedirs(out, exist_ok=True)
    if not a.no_bisect:
        progs = prefilter(progs, a.zy, out)
    progs = drop_escapes(progs, a.zy, out)
    bad = ac.check_programs(progs, a.zy, out)
    print(f"programs in {out}; {bad} with differences")


if __name__ == "__main__":
    main()
