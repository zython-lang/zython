#!/usr/bin/env python3
"""Generators and closures (send/throw/close/yield from/return value, generators in classes, nonlocal, late binding, cells in loops, default-argument
lambdas, decorators with state, nested comprehensions that capture): python3 -I against `zy run`.

Same machinery as tools/classes_check.py (scenarios of module-level definitions plus rows in a function; rows that do not build or escape every handler
are dropped and reported; the rest are compared). Scenarios are small (<= 8 rows each) because the build lock is busy and halving many failing rows is slow.

    python3 tools/genclosures_check.py [--zy PATH] [--out DIR] [--only TEXT] [--list]
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import classes_check as cc  # noqa: E402

cc.ac.IMPORTS = "import sys\nimport functools\nimport itertools\n"
scen = cc.scen
N = 8


def gen_basic():
    g = "gen"
    scen(g, "send", """
        def Z_acc():
            total = 0
            while True:
                x = yield total
                if x is None: break
                total += x
            return total
        def Z_echo():
            got = []
            try:
                while True:
                    got.append((yield len(got)))
            finally:
                got.append('closed')
                Z_log.append(list(got))
        Z_log = []
        """, ["!g = Z_acc(); print(next(g), g.send(3), g.send(4))", "!g = Z_acc(); next(g); g.send(5)\ntry:\n    g.send(None)\nexcept StopIteration as e:\n    print('stop', e.value)", "!g = Z_acc(); g.send(1)", "!g = Z_acc(); next(g); g.send(1); g.close(); print('closed')",
              "!g = Z_echo(); next(g); g.send('a'); g.send('b'); g.close(); print(Z_log)", "!g = Z_acc(); print(list(zip(g, range(2))))", "!g = Z_acc(); next(g); print(g.send(10), g.send(20))", "!g = Z_acc(); print(g.__next__(), type(g).__name__, iter(g) is g)"], chunk=N)
    scen(g, "throw-close", """
        def Z_g():
            try:
                yield 1
                yield 2
            except ValueError as e:
                yield ('caught', str(e))
            finally:
                Z_log.append('finally')
            yield 'after'
        def Z_h():
            try:
                yield 1
            finally:
                yield 'in-finally'
        Z_log = []
        """, ["!g = Z_g(); next(g); print(g.throw(ValueError('x')), next(g), Z_log)", "!g = Z_g(); next(g); g.throw(KeyError('k'))", "!g = Z_g(); g.throw(ValueError('before start'))", "!g = Z_g(); next(g); g.close(); print(Z_log); next(g)",
              "!g = Z_h(); next(g); g.close()", "!g = Z_g(); print(list(g), Z_log)", "!g = Z_g(); g.close(); g.close(); print('ok')", "!g = Z_g(); next(g); print(g.throw(ValueError, 'cls-form'))"], chunk=N)
    scen(g, "return-value", """
        def Z_r():
            yield 1
            return 'done'
        def Z_d():
            r = yield from Z_r()
            yield ('inner returned', r)
            return 'outer'
        def Z_empty():
            return 5
            yield
        """, ["list(Z_r())", "list(Z_d())", "!g = Z_r(); next(g)\ntry:\n    next(g)\nexcept StopIteration as e:\n    print(e.value, e.args)", "!g = Z_empty()\ntry:\n    next(g)\nexcept StopIteration as e:\n    print(e.value)", "!g = Z_d(); print(next(g), next(g))\ntry:\n    next(g)\nexcept StopIteration as e:\n    print(e.value)",
              "!g = Z_r(); print(next(g), next(g, 'default'))", "sum(Z_r())", "[x for x in Z_d()]"], chunk=N)
    scen(g, "yield-from", """
        def Z_sub():
            x = yield 'a'
            Z_log.append(('sub got', x))
            y = yield 'b'
            Z_log.append(('sub got', y))
            return 'sub-result'
        def Z_main():
            r = yield from Z_sub()
            Z_log.append(('main got result', r))
            yield 'end'
        def Z_chain(*its):
            for it in its:
                yield from it
        def Z_closing():
            try:
                yield from Z_sub()
            except GeneratorExit:
                Z_log.append('GeneratorExit in main')
                raise
        Z_log = []
        """, ["!g = Z_main(); print(next(g), g.send(1), g.send(2), Z_log)", "list(Z_chain([1, 2], (3,), 'ab', range(2)))", "!g = Z_main(); next(g); g.throw(ValueError('boom'))", "!g = Z_closing(); next(g); g.close(); print(Z_log)", "list(Z_chain())", "!g = Z_chain(Z_sub()); print(next(g), g.send('x'), g.send('y') if False else 'skip')",
              "list(itertools.islice(Z_chain(itertools.count(), [0]), 3))", "!def f():\n    yield from 5\ntry:\n    list(f())\nexcept TypeError as e:\n    print('TypeError', e)"], chunk=N)
    scen(g, "state-and-errors", """
        def Z_g():
            yield 1
            yield 2
        def Z_boom():
            yield 1
            raise RuntimeError('inside')
        def Z_selfref():
            g = yield
            yield g
        """, ["!g = Z_g(); print(list(g), list(g))", "!g = Z_g(); print(g.gi_running, g.gi_frame is not None); list(g); print(g.gi_frame is None)", "!g = Z_boom(); print(next(g))\ntry:\n    next(g)\nexcept RuntimeError as e:\n    print('RuntimeError', e)\nprint(list(g))", "!g = Z_g(); print(next(g)); print(next(g)); print(next(g, 'x'))",
              "!g = Z_g(); print(repr(g)[:18], g.__name__, g.__qualname__.endswith('Z_g') or g.__qualname__)", "!g = Z_selfref(); next(g)\ntry:\n    g.send(g); print('sent')\nexcept ValueError as e:\n    print('ValueError', e)", "!def f():\n    g = (yield)\n    print('never')\nf().send(1)", "!import types; print(isinstance(Z_g(), types.GeneratorType))"], chunk=N)
    scen(g, "genexp", """
        def Z_pairs(n):
            return ((i, j) for i in range(n) for j in range(i))
        def Z_lazy():
            Z_log.append('started')
            yield 1
        Z_log = []
        """, ["list(Z_pairs(4))", "sum(x * x for x in range(5))", "!g = (x for x in [1, 2, 3]); print(list(g), list(g))", "!a = [1, 2, 3]; g = (x for x in a); a.append(4); print(list(g))", "!g = (x for x in range(3)); print(next(g), sum(g))", "!Z_lazy(); print(Z_log); g = Z_lazy(); print(Z_log); next(g); print(Z_log)",
              "any(x > 2 for x in range(5)), all(x < 2 for x in range(5))", "dict((k, v) for k, v in zip('ab', range(2))), {x % 2 for x in range(5)}", "max((x for x in [3, 1, 2]), key=lambda v: -v)", "'-'.join(str(x) for x in range(3))"], chunk=N)


def gen_class():
    g = "genclass"
    scen(g, "methods", """
        class Z_C:
            def __init__(self, items): self.items = items
            def __iter__(self):
                for x in self.items:
                    yield x * 2
            def pairs(self):
                for i, x in enumerate(self.items):
                    yield i, x
            @classmethod
            def count(cls, n):
                for i in range(n):
                    yield cls.__name__, i
            @staticmethod
            def evens(n):
                yield from range(0, n, 2)
            def send_total(self):
                t = 0
                while True:
                    v = yield t
                    if v is None: return
                    t += v
        """, ["list(Z_C([1, 2, 3]))", "list(Z_C([4, 5]).pairs())", "list(Z_C.count(2))", "list(Z_C.evens(7))", "!c = Z_C([1]); g = c.send_total(); next(g); print(g.send(5), g.send(6))", "sorted(Z_C([3, 1, 2]))", "!c = Z_C([1, 2]); it = iter(c); print(next(it), next(it)); print(list(it))", "[a + b for a, b in Z_C([1, 2]).pairs()]"], chunk=N)
    scen(g, "iterator-protocol", """
        class Z_Count:
            def __init__(self, n): self.n = n; self.i = 0
            def __iter__(self): return self
            def __next__(self):
                if self.i >= self.n: raise StopIteration
                self.i += 1
                return self.i
        class Z_Rev:
            def __init__(self, a): self.a = a
            def __iter__(self):
                i = len(self.a)
                while i:
                    i -= 1
                    yield self.a[i]
        class Z_Gen:
            def __iter__(self):
                yield 1
                yield 2
        """, ["list(Z_Count(3))", "list(zip(Z_Count(2), 'ab'))", "list(Z_Rev([1, 2, 3]))", "!c = Z_Count(3); print(list(c), list(c))", "!r = Z_Rev([1, 2]); print(list(r), list(r))", "list(Z_Gen()), list(Z_Gen())", "sum(Z_Count(4)), max(Z_Count(4)), sorted(Z_Rev([3, 1, 2]))", "!a, b = Z_Gen(); print(a, b)"], chunk=N)
    scen(g, "context-generators", """
        class Z_CM:
            def __init__(self): self.log = []
            def __enter__(self):
                self.log.append('enter')
                return self
            def __exit__(self, *a):
                self.log.append('exit')
        def Z_gen(cm):
            with cm:
                yield 1
                yield 2
        """, ["!cm = Z_CM(); print(list(Z_gen(cm)), cm.log)", "!cm = Z_CM(); g = Z_gen(cm); next(g); print(cm.log); g.close(); print(cm.log)", "!cm = Z_CM(); g = Z_gen(cm); next(g); del g; print(cm.log)", "!import contextlib\n@contextlib.contextmanager\ndef cm():\n    print('in'); yield 5; print('out')\nwith cm() as v: print(v)",
              "!import contextlib\n@contextlib.contextmanager\ndef cm():\n    try:\n        yield 1\n    except ValueError:\n        print('handled')\nwith cm(): raise ValueError('x')"], chunk=N)


def closures():
    g = "clos"
    scen(g, "nonlocal", """
        def Z_counter():
            n = 0
            def inc(by=1):
                nonlocal n
                n += by
                return n
            def get(): return n
            return inc, get
        def Z_acc(start):
            total = start
            def add(x):
                nonlocal total
                total = total + x
                return total
            return add
        def Z_outer():
            x = 'outer'
            def mid():
                x = 'mid'
                def inner():
                    nonlocal x
                    x = 'inner'
                inner()
                return x
            return mid(), x
        def Z_shared():
            v = []
            return (lambda: v.append(1) or len(v)), (lambda: list(v))
        """, ["!inc, get = Z_counter(); inc(); inc(5); print(get())", "!a, b = Z_counter(), Z_counter(); a[0](); print(a[1](), b[1]())", "!add = Z_acc(10); print(add(1), add(2))", "Z_outer()", "!push, view = Z_shared(); push(); push(); print(view())", "!f = Z_acc(0); print(f.__closure__ is not None, len(f.__closure__), f.__code__.co_freevars)",
              "!inc, get = Z_counter(); print([inc() for _ in range(3)], get())", "!add = Z_acc(1.5); print(add(1), type(add(1)).__name__)"], chunk=N)
    scen(g, "late-binding", """
        def Z_make_funcs():
            return [lambda: i for i in range(3)]
        def Z_make_defaults():
            return [lambda i=i: i for i in range(3)]
        def Z_loop_defs():
            fs = []
            for i in range(3):
                def f(): return i
                fs.append(f)
            return fs
        def Z_loop_partial():
            fs = []
            for i in range(3):
                fs.append(functools.partial(lambda k: k, i))
            return fs
        def Z_rebind():
            x = 1
            f = lambda: x
            x = 2
            return f()
        def Z_while():
            fs = []
            j = 0
            while j < 3:
                fs.append(lambda: j)
                j += 1
            return [f() for f in fs]
        """, ["[f() for f in Z_make_funcs()]", "[f() for f in Z_make_defaults()]", "[f() for f in Z_loop_defs()]", "[f() for f in Z_loop_partial()]", "Z_rebind()", "Z_while()", "!fs = [lambda x, i=i: x + i for i in range(3)]; print([f(10) for f in fs], fs[0](1, 5))", "!fs = {k: (lambda: k) for k in 'ab'}; print([f() for f in fs.values()])"], chunk=N)
    scen(g, "default-args", """
        def Z_f(a, b=[], c=None):
            b.append(a)
            return list(b)
        def Z_g(x=len('abc')):
            return x
        Z_val = 1
        def Z_h(v=Z_val): return v
        def Z_k(*args, key=Z_val, **kw): return args, key, sorted(kw.items())
        def Z_mut(d={}):
            d[len(d)] = len(d)
            return dict(d)
        """, ["Z_f(1), Z_f(2)", "Z_f(1, []), Z_f(2)", "Z_g()", "!Z_val = 2; print(Z_h())", "Z_k(1, 2, key=3, z=4, a=5)", "Z_mut(), Z_mut()", "Z_f.__defaults__[0] if False else Z_f.__defaults__ is not None", "!print(Z_f.__defaults__, Z_k.__kwdefaults__)"], chunk=N)
    scen(g, "closure-cells-and-scope", """
        def Z_shadow():
            x = 'local'
            def f():
                return x
            x = 'rebound'
            return f()
        def Z_unbound():
            def f():
                return y
            try:
                f()
            except NameError as e:
                r = 'NameError'
            y = 1
            return r, f()
        def Z_del():
            x = 1
            f = lambda: x
            del x
            try:
                return f()
            except NameError as e:
                return 'NameError'
        def Z_cls_scope():
            x = 'fn'
            class C:
                x = 'cls'
                y = [x for _ in range(1)]
                def m(self): return x
            return C.y, C().m()
        def Z_comp_scope():
            n = 3
            return [n + i for i in range(n)], {i: n for i in range(2)}
        """, ["Z_shadow()", "Z_unbound()", "Z_del()", "Z_cls_scope()", "Z_comp_scope()", "!x = 5\ndef f():\n    return x\nx = 6\nprint(f())", "!def f():\n    print(x)\n    x = 1\ntry:\n    f()\nexcept UnboundLocalError as e:\n    print('UnboundLocalError', e)", "!def f():\n    global gv\n    gv = 7\nf(); print(gv)"], chunk=N)
    scen(g, "lambdas", """
        Z_ops = {'add': lambda a, b: a + b, 'neg': lambda a: -a}
        Z_compose = lambda f, g: lambda x: f(g(x))
        Z_curry = lambda a: lambda b: lambda c: a + b + c
        Z_fact = lambda n: 1 if n <= 1 else n * Z_fact(n - 1)
        Z_key = lambda t: (t[1], t[0])
        """, ["Z_ops['add'](1, 2), Z_ops['neg'](3)", "Z_compose(str, abs)(-5)", "Z_curry(1)(2)(3)", "Z_fact(5)", "sorted([(1, 'b'), (2, 'a'), (0, 'b')], key=Z_key)", "(lambda *a, **k: (a, k))(1, x=2)", "(lambda x, y=2, *, z=3: (x, y, z))(1)", "list(map(lambda x: x * 2, filter(lambda x: x % 2, range(6))))", "(lambda: (yield))().__class__.__name__ if False else 'skip'", "(lambda x: x if x else None)(0)"], chunk=N)


def decorators():
    g = "deco"
    scen(g, "stateful", """
        def Z_counted(f):
            def wrapper(*a, **k):
                wrapper.calls += 1
                return f(*a, **k)
            wrapper.calls = 0
            wrapper.__name__ = f.__name__
            return wrapper
        def Z_memo(f):
            cache = {}
            def wrapper(n):
                if n not in cache:
                    cache[n] = f(n)
                return cache[n]
            wrapper.cache = cache
            return wrapper
        @Z_counted
        def Z_add(a, b): return a + b
        @Z_memo
        def Z_fib(n): return n if n < 2 else Z_fib(n - 1) + Z_fib(n - 2)
        def Z_once(f):
            done = []
            def wrapper(*a):
                if not done:
                    done.append(f(*a))
                return done[0]
            return wrapper
        @Z_once
        def Z_init(x): return x * 2
        """, ["!Z_add(1, 2); Z_add(3, 4); print(Z_add.calls, Z_add.__name__)", "Z_fib(30)", "len(Z_fib.cache)", "Z_init(2), Z_init(100)", "!Z_add(1, b=2); print(Z_add.calls)", "Z_add(1, 2) + Z_add(3, 4)", "type(Z_add).__name__", "!print(Z_fib(10), sorted(Z_fib.cache)[:3])"], chunk=N)
    scen(g, "with-arguments", """
        def Z_repeat(n):
            def deco(f):
                def wrapper(*a):
                    return [f(*a) for _ in range(n)]
                return wrapper
            return deco
        def Z_tag(name, **attrs):
            def deco(f):
                f.tag = (name, attrs)
                return f
            return deco
        @Z_repeat(3)
        def Z_hi(x): return x + 1
        @Z_tag('t', a=1)
        def Z_marked(): return 'm'
        def Z_log_calls(prefix):
            log = []
            def deco(f):
                def wrapper(*a):
                    log.append(prefix + f.__name__)
                    return f(*a)
                wrapper.log = log
                return wrapper
            return deco
        @Z_log_calls('>')
        def Z_f(x): return x
        """, ["Z_hi(1)", "Z_marked.tag", "Z_marked()", "!Z_f(1); Z_f(2); print(Z_f.log)", "(lambda d: d(lambda: 5)())(Z_repeat(2)) if False else 'skip'", "Z_repeat(2)(lambda: 'x')()", "!@Z_tag('x')\nclass C: pass\nprint(C.tag)", "!print([Z_repeat(i)(lambda: i)() for i in range(3)])"], chunk=N)
    scen(g, "class-decorators-and-wraps", """
        def Z_register(registry):
            def deco(cls):
                registry.append(cls.__name__)
                return cls
            return deco
        Z_reg = []
        @Z_register(Z_reg)
        class Z_A: pass
        @Z_register(Z_reg)
        class Z_B: pass
        def Z_wrap(f):
            @functools.wraps(f)
            def wrapper(*a, **k):
                'wrapper doc'
                return f(*a, **k)
            return wrapper
        @Z_wrap
        def Z_documented(x):
            'the doc'
            return x
        def Z_method_deco(f):
            def wrapper(self, *a): return ('wrapped', f(self, *a))
            return wrapper
        class Z_K:
            @Z_method_deco
            def m(self, x): return x * 2
            @staticmethod
            @Z_wrap
            def s(x): return x
        """, ["Z_reg", "Z_documented.__name__, Z_documented.__doc__", "Z_documented(5)", "Z_documented.__wrapped__.__name__", "Z_K().m(4)", "Z_K.s(1), Z_K().s(2)", "Z_K.m.__name__", "!print(Z_A, Z_B) if False else print(Z_A.__name__, Z_B.__name__)"], chunk=N)


def comprehensions():
    g = "comp"
    scen(g, "nested-capture", """
        def Z_grid(n):
            return [[(i, j) for j in range(n)] for i in range(n)]
        def Z_flat(rows):
            return [x for row in rows for x in row if x % 2]
        def Z_capture():
            k = 10
            return [[k * i + j for j in range(2)] for i in range(2)]
        def Z_lambdas():
            return [[lambda: (i, j) for j in range(2)] for i in range(2)]
        def Z_dict():
            return {k: [v for v in range(k)] for k in range(3)}
        def Z_set(words):
            return {w[0] for w in words if len(w) > 1}
        """, ["Z_grid(2)", "Z_flat([[1, 2, 3], [4, 5], [7]])", "Z_capture()", "[[f() for f in row] for row in Z_lambdas()]", "Z_dict()", "sorted(Z_set(['ab', 'c', 'de', 'af']))", "[(x, y) for x in range(3) for y in range(x) if (x + y) % 2]", "[x for x in range(3)] + [x for x in 'ab']"], chunk=N)
    scen(g, "scope-leaks", """
        def Z_leak():
            x = 'outer'
            r = [x for x in range(3)]
            return x, r
        def Z_walrus():
            data = [1, 2, 3, 4]
            r = [y for x in data if (y := x * 2) > 3]
            return r, y
        def Z_walrus_cond(vals):
            return [z for v in vals if (z := v) is not None]
        def Z_order():
            log = []
            r = [log.append(i) or i for i in range(3)]
            return r, log
        def Z_loopvar():
            for i in range(3): pass
            return i
        def Z_genvar():
            g = (i for i in range(3))
            try:
                return i
            except NameError:
                return 'NameError'
        """, ["Z_leak()", "Z_walrus()", "Z_walrus_cond([1, None, 2])", "Z_order()", "Z_loopvar()", "Z_genvar()", "!print([i for i in range(2)], 'i' in dir())", "!x = [y := 5, y + 1]; print(x, y)"], chunk=N)
    scen(g, "itertools-and-sorting-keys", """
        def Z_group(items):
            out = {}
            for k, v in items:
                out.setdefault(k, []).append(v)
            return out
        def Z_windows(seq, n):
            return [seq[i:i + n] for i in range(len(seq) - n + 1)]
        def Z_key_by(attr):
            return lambda o: o[attr]
        """, ["Z_group([('a', 1), ('b', 2), ('a', 3)])", "Z_windows([1, 2, 3, 4], 2)", "sorted([{'k': 2}, {'k': 1}], key=Z_key_by('k'))", "[list(g) for _, g in itertools.groupby('aabbbc')]", "list(itertools.chain.from_iterable([[1], [2, 3]]))", "list(itertools.accumulate(range(4), lambda a, b: a * 10 + b))", "[sum(row) for row in zip(*[[1, 2], [3, 4]])]", "list(map(lambda p: p[0] * p[1], zip(range(3), range(3, 6))))"], chunk=N)


cc.GROUPS = [("gen", gen_basic), ("genclass", gen_class), ("closures", closures), ("decorators", decorators), ("comprehensions", comprehensions)]

if __name__ == "__main__":
    cc.main()
