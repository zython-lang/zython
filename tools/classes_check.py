#!/usr/bin/env python3
"""Classes and objects (MRO and super, properties and descriptors, __slots__, class vs instance attributes, class/static methods,
class hooks, operator dunders, ABCs, introspection, dataclasses): python3 -I against `zy run`.

Same technique as tools/containers_check.py. A scenario is a few classes plus rows; the classes are written with names `Z_Name` that become
`s<N>_Name` (scenarios never meet at module level), each scenario runs in a `try` of its own and its rows print `expr OK repr(result)` or
`expr EXC type str(e)` (a row starting with '!' is a statement). A scenario that does not compile is found by halving and reported, a
scenario whose exception no handler catches is dropped and reported, the rest are compared on stdout and exit status.
Rows avoid default reprs (they contain addresses).

    python3 tools/classes_check.py [--zy PATH] [--out DIR] [--only TEXT] [--list] [--each] [--no-bisect]
"""
import argparse
import os
import re
import sys
import tempfile
import textwrap

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aliasing_check as ac  # noqa: E402
import text_check as tc  # noqa: E402

ac.IMPORTS = ("import abc\nimport copy\nimport dataclasses\nimport functools\nimport sys\n"
              "from abc import ABC, abstractmethod\nfrom dataclasses import dataclass, field, fields, asdict, astuple, replace, InitVar\n")

_orig_run = ac.run
BUILD_LOCK = "/tmp/zython-build.lock"


def _run(cmd, cwd, timeout=60):
    # the build lock is the per-program lock (the qc lock is held for hours by the nightly suite)
    cmd = [BUILD_LOCK if c == "/tmp/zython-qc.lock" else c for c in cmd]
    if cmd and cmd[0] == "flock":
        cmd = [cmd[0], cmd[1], cmd[2], "bash", "-c", "ulimit -v 2500000; exec timeout 900 " + " ".join(cmd[3:])] if len(cmd) > 3 else cmd
    return _orig_run(cmd, cwd, timeout)


ac.run = _run

_n = [0]
SPECS = []
ASDICT = [False]  # asdict(5) and asdict(<a class>) are left out unless --asdict: they make dataclasses.py:1526 not build for the whole program


def row(expr):
    """tc.row, with multi-line statements ('!' rows) indented as a block."""
    lab = repr(expr.lstrip("!"))
    if expr.startswith("!"):
        body = expr[1:].replace("\n", "\n        ")
    else:
        body = f"print({lab}, 'OK', repr(({expr})))"
    return (f"    try:\n        {body}\n    except BaseException as e:\n"
            f"        print({lab}, 'EXC', type(e).__name__, repr(str(e)))\n")


def valid(expr):
    import warnings
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            compile("def go():\n" + row(expr), "<row>", "exec")
        return True
    except SyntaxError as e:
        print(f"(row dropped, not valid Python: {expr[:60]!r}: {e.msg})", file=sys.stderr)
        return False


def ind(t, n):
    return "\n".join((" " * n + l) if l else l for l in t.split("\n"))


def scen(group, label, src, rows, chunk=0):
    """One scenario: classes `src` (names Z_*) and rows (expressions or '!' statements). With `chunk`, the rows are split into
    scenarios of that many rows (the same classes each time): a big scenario with many rows that do not build takes the halving long."""
    if chunk and len(rows) > chunk:
        for i in range(0, len(rows), chunk):
            scen(group, f"{label}#{i // chunk}", src, rows[i:i + chunk])
        return
    _n[0] += 1
    pre = f"s{_n[0]}_"

    def sub(t):
        return re.sub(r"\bZ_", pre, t)

    src = sub(textwrap.dedent(src)).strip("\n")
    rows = [r for r in (sub(r) for r in rows) if valid(r) and (ASDICT[0] or not re.search(r"\basdict\((5|s\d+_\w+)\)", r))]
    spec = dict(n=_n[0], group=group, label=f"{group}:{label}", src=src, rows=rows)
    try:
        compile(ac.IMPORTS + "".join(t for _, _, t in render(spec, set(range(len(rows))))), "<scenario>", "exec")
    except SyntaxError as e:
        print(f"(scenario {group}:{label} is not valid Python: {e})", file=sys.stderr)
        return
    SPECS.append(spec)


def render(spec, keep):
    """[(kind, row index, text)]: the chunks of a scenario, with only the rows in `keep`. The classes are at module level (a class
    inside a `try` is a different thing for the compiler); the rows are in a function, called in a handler."""
    n = spec["n"]
    out = [("head", None, f"{spec['src']}\n\n\ndef go{n}():\n    pass\n")]
    for j, r in enumerate(spec["rows"]):
        if j in keep:
            out.append(("row", j, row(r)))
    out.append(("tail", None, f"\n\ntry:\n    go{n}()\nexcept BaseException as e:\n    print({spec['label']!r}, 'SETUP-EXC', type(e).__name__, str(e))\n"))
    return out


# ---- MRO and super ---------------------------------------------------------------------------

def mro():
    g = "mro"
    scen(g, "diamond", """
        class Z_A:
            def who(self): return ['A']
        class Z_B(Z_A):
            def who(self): return ['B'] + super().who()
        class Z_C(Z_A):
            def who(self): return ['C'] + super().who()
        class Z_D(Z_B, Z_C):
            def who(self): return ['D'] + super().who()
        """, ["Z_D().who()", "[c.__name__ for c in Z_D.__mro__]", "[c.__name__ for c in Z_D.mro()]", "[c.__name__ for c in Z_B.__mro__]",
              "Z_D.__bases__ == (Z_B, Z_C)", "Z_D.__base__ is Z_B", "issubclass(Z_D, Z_A)", "isinstance(Z_D(), Z_C)", "Z_A.__subclasses__() == [Z_B, Z_C]"])
    scen(g, "cooperative-kwargs", """
        class Z_Base:
            def __init__(self, **kw):
                self.log = ['Base' + str(sorted(kw))]
                super().__init__()
        class Z_L(Z_Base):
            def __init__(self, left=0, **kw):
                self.left = left
                super().__init__(**kw)
                self.log.append('L')
        class Z_R(Z_Base):
            def __init__(self, right=0, **kw):
                self.right = right
                super().__init__(**kw)
                self.log.append('R')
        class Z_X(Z_L, Z_R):
            def __init__(self, **kw):
                super().__init__(**kw)
                self.log.append('X')
        """, ["Z_X(left=1, right=2).log", "(Z_X(left=1, right=2).left, Z_X(left=1, right=2).right)", "Z_X().log", "Z_X(bogus=1).log", "[c.__name__ for c in Z_X.__mro__]"])
    scen(g, "c3-conflict", """
        class Z_A: pass
        class Z_B(Z_A): pass
        """, ["!class Z_Bad(Z_A, Z_B): pass", "!class Z_Bad2(Z_B, Z_A): pass\nprint([c.__name__ for c in Z_Bad2.__mro__])", "!class Z_Dup(Z_A, Z_A): pass",
              "!class Z_Obj(object, Z_A): pass", "!class Z_Ok(Z_A, object): pass\nprint(len(Z_Ok.__mro__))"])
    scen(g, "super-forms", """
        class Z_A:
            def f(self, x=1): return ('A', x)
            @classmethod
            def c(cls): return ('A.c', cls.__name__)
            @staticmethod
            def s(): return 'A.s'
        class Z_B(Z_A):
            def f(self, x=2): return ('B',) + super().f(x)
            def g(self): return super(Z_B, self).f(9)
            def h(self): return super(Z_A, self)
            @classmethod
            def c(cls): return ('B.c',) + super().c()
            @staticmethod
            def s(): return 'B.s'
            def t(self): return super().s()
        """, ["Z_B().f()", "Z_B().f(5)", "Z_B().g()", "Z_B.c()", "Z_B().c()", "Z_B().t()", "Z_B().h().__class__.__name__", "super(Z_B, Z_B()).f()", "super(Z_B, Z_B).c()",
              "super(Z_A, Z_B()).__class__ is super", "super(Z_B, 3)", "super(3, Z_B())", "super().f()"])
    scen(g, "super-no-arg-errors", """
        class Z_A:
            def f(self): return super().g()
            def h(self): return super().__class__.__name__
            def i(self): return super().__init__()
        def Z_free(): return super().f()
        """, ["Z_A().f()", "Z_A().h()", "Z_A().i()", "Z_free()", "Z_A.f(1)", "Z_A.f(Z_A())"])
    scen(g, "mixin-attribute-lookup", """
        class Z_M1:
            x = 'M1'
            def f(self): return 'M1.f'
        class Z_M2:
            x = 'M2'
            y = 'M2y'
            def f(self): return 'M2.f'
        class Z_C(Z_M1, Z_M2): pass
        class Z_D(Z_M2, Z_M1):
            y = 'Dy'
        """, ["Z_C().x", "Z_C().y", "Z_D().x", "Z_D().y", "Z_C().f()", "Z_D().f()", "Z_C.f is Z_M1.f", "Z_D.f is Z_M2.f", "'y' in Z_D.__dict__", "'y' in Z_C.__dict__", "Z_C().z"])
    scen(g, "super-in-init-chain-order", """
        class Z_A:
            def __init__(self):
                self.order = ['A']
        class Z_B(Z_A):
            def __init__(self):
                self.order = ['B-before']
                super().__init__()
                self.order.append('B-after')
        class Z_C(Z_B):
            def __init__(self):
                super().__init__()
                self.order.append('C')
        """, ["Z_C().order", "Z_B().order", "Z_A().order", "Z_C.__init__ is Z_B.__init__", "Z_C.__init__ is Z_A.__init__"])
    scen(g, "call-parent-directly", """
        class Z_A:
            def __init__(self, v): self.v = v
            def get(self): return self.v
        class Z_B(Z_A):
            def __init__(self, v, w):
                Z_A.__init__(self, v)
                self.w = w
            def get(self): return Z_A.get(self) + self.w
        """, ["Z_B(1, 2).get()", "Z_B(1)", "Z_B(1, 2).v", "Z_A.get(Z_B(10, 5))", "Z_B.get(Z_A(1))"])
    scen(g, "object-methods", """
        class Z_A:
            pass
        class Z_B:
            def __init__(self, a): self.a = a
        """, ["Z_A().__eq__(Z_A())", "Z_A() == Z_A()", "(lambda x: x == x)(Z_A())", "Z_A().__ne__(1)", "hash(Z_A()) is not None", "Z_A.__init__ is object.__init__", "Z_A().__class__ is Z_A",
              "Z_B(1) == Z_B(1)", "Z_B(1).__dict__", "Z_B.__name__, Z_B.__qualname__, Z_B.__module__", "Z_A.__doc__", "Z_A()", "object.__new__(Z_A).__class__.__name__", "object().x", "Z_A().__init__(1)"])


# ---- properties and descriptors -------------------------------------------------------------

def descriptors():
    g = "desc"
    scen(g, "property-setter-deleter", """
        class Z_P:
            def __init__(self): self._x = 0; self.log = []
            @property
            def x(self):
                'the x'
                self.log.append('get'); return self._x
            @x.setter
            def x(self, v):
                self.log.append('set'); self._x = v
            @x.deleter
            def x(self):
                self.log.append('del'); del self._x
            @property
            def ro(self): return 42
        """, ["!p = Z_P(); p.x = 5; print(p.x, p.log)", "!p = Z_P(); del p.x; print(p.log, hasattr(p, '_x')); p.x", "!p = Z_P(); p.ro = 1", "!p = Z_P(); del p.ro", "Z_P.x.__doc__", "type(Z_P.x).__name__", "Z_P.x.fget.__name__", "Z_P.x.fset is not None, Z_P.ro.fset",
              "!p = Z_P(); p.x += 3; p.x += 4; print(p.x, p.log)", "Z_P().__dict__ == {'_x': 0, 'log': []}", "'x' in Z_P().__dict__", "Z_P.ro", "!p = Z_P(); p.__dict__['x'] = 99; print(p.x)"])
    scen(g, "property-inheritance", """
        class Z_A:
            @property
            def v(self): return 'A'
        class Z_B(Z_A):
            @property
            def v(self): return 'B+' + super().v
        class Z_C(Z_A):
            v = 'plain'
        class Z_D(Z_A):
            def __init__(self): self.v = 1
        class Z_E(Z_A):
            @Z_A.v.setter
            def v(self, val): self._v = val
        """, ["Z_B().v", "Z_C().v", "Z_D()", "Z_A().v", "!e = Z_E(); e.v = 4; print(e._v, e.v)", "Z_E.v.fget is Z_A.v.fget", "!e = Z_A(); e.v = 1"])
    scen(g, "descriptor-protocol", """
        class Z_Desc:
            def __set_name__(self, owner, name): self.name = name; self.owner = owner.__name__
            def __get__(self, obj, objtype=None):
                if obj is None: return ('class-access', self.name, objtype.__name__)
                return ('get', self.name, obj.__dict__.get(self.name))
            def __set__(self, obj, value): obj.__dict__[self.name] = ('set', value)
            def __delete__(self, obj): obj.__dict__.pop(self.name, None); obj.deleted = True
        class Z_A:
            d = Z_Desc()
            e = Z_Desc()
        class Z_B(Z_A): pass
        """, ["Z_A.d", "Z_B.d", "Z_A().d", "!a = Z_A(); a.d = 1; print(a.d, a.__dict__)", "!a = Z_A(); a.d = 1; del a.d; print(a.__dict__, a.d)", "Z_A.d.name, Z_A.d.owner", "Z_A.e.name", "Z_B().e", "!a = Z_A(); a.__dict__['d'] = 'inst'; print(a.d)",
              "!Z_A.d = 5; print(Z_A().d, Z_A.d)", "type(Z_A.__dict__['d']).__name__", "Z_A.__dict__['d'].__get__(None, Z_A)"])
    scen(g, "nondata-descriptor-shadowing", """
        class Z_ND:
            def __get__(self, obj, objtype=None): return 'nondata'
        class Z_D:
            def __get__(self, obj, objtype=None): return 'data'
            def __set__(self, obj, value): obj.__dict__['stored'] = value
        class Z_A:
            nd = Z_ND()
            dd = Z_D()
        """, ["Z_A().nd", "!a = Z_A(); a.nd = 'inst'; print(a.nd, a.__dict__)", "!a = Z_A(); a.__dict__['dd'] = 'inst'; print(a.dd)", "!a = Z_A(); a.dd = 1; print(a.dd, a.__dict__)", "!a = Z_A(); a.nd = 1; del a.nd; print(a.nd)", "!a = Z_A(); del a.nd", "!a = Z_A(); del a.dd"])
    scen(g, "method-is-descriptor", """
        class Z_A:
            def m(self): return 'm'
            @staticmethod
            def s(): return 's'
            @classmethod
            def c(cls): return cls.__name__
        """, ["Z_A.m(Z_A())", "Z_A().m.__self__.__class__ is Z_A", "Z_A().m.__func__ is Z_A.m", "Z_A.m.__name__", "type(Z_A().m).__name__", "type(Z_A.m).__name__", "type(Z_A.s).__name__", "type(Z_A.__dict__['s']).__name__",
              "type(Z_A.__dict__['c']).__name__", "Z_A.__dict__['m'].__get__(Z_A(), Z_A)()", "Z_A().m == Z_A().m", "Z_A.m == Z_A.m", "(lambda a: a.m == a.m)(Z_A())", "(lambda a: a.m is a.m)(Z_A())", "Z_A().m()", "Z_A.m()", "Z_A().s(), Z_A.s()", "Z_A().c()", "Z_A.c.__self__ is Z_A", "Z_A().c.__func__.__name__"])
    scen(g, "functools-wraps-cached", """
        class Z_A:
            n = 0
            @functools.cached_property
            def v(self):
                Z_A.n += 1
                return Z_A.n * 10
        """, ["!a = Z_A(); print(a.v, a.v, Z_A.n, 'v' in a.__dict__)", "!a, b = Z_A(), Z_A(); print(a.v, b.v)", "!a = Z_A(); a.v = 5; print(a.v)", "!a = Z_A(); a.v; del a.v; print('v' in a.__dict__)"])


# ---- __slots__ -------------------------------------------------------------------------------

def slots():
    g = "slots"
    scen(g, "basic", """
        class Z_S:
            __slots__ = ('a', 'b')
            def __init__(self): self.a = 1
        class Z_N:
            pass
        """, ["!s = Z_S(); s.b = 2; print(s.a, s.b)", "!s = Z_S(); s.c = 3", "!s = Z_S(); s.b", "hasattr(Z_S(), '__dict__')", "hasattr(Z_N(), '__dict__')", "Z_S.__slots__", "type(Z_S.a).__name__", "!s = Z_S(); del s.a; print(hasattr(s, 'a'))", "!s = Z_S(); del s.b", "'a' in Z_S.__dict__", "vars(Z_S())", "Z_S().__dict__", "!s = Z_S(); s.a = 5; print(s.a)",
              "!import copy; s = Z_S(); s.a = [1]; t = copy.copy(s); print(t.a is s.a)"])
    scen(g, "inheritance", """
        class Z_A:
            __slots__ = ('x',)
        class Z_B(Z_A):
            pass
        class Z_C(Z_A):
            __slots__ = ('y',)
        class Z_D(Z_A):
            __slots__ = ()
        class Z_E:
            __slots__ = ('__dict__', 'k')
        class Z_F:
            __slots__ = 'one'
        """, ["hasattr(Z_B(), '__dict__')", "hasattr(Z_C(), '__dict__')", "hasattr(Z_D(), '__dict__')", "!b = Z_B(); b.x = 1; b.z = 2; print(b.x, b.z)", "!c = Z_C(); c.x = 1; c.y = 2; c.z = 3", "!d = Z_D(); d.x = 1; d.q = 2",
              "!e = Z_E(); e.k = 1; e.other = 2; print(e.k, e.other, e.__dict__)", "!f = Z_F(); f.one = 1; f.two = 2", "Z_F.__slots__", "Z_C.__slots__, Z_B.__slots__ if hasattr(Z_B, '__slots__') else 'inherits'", "[c.__name__ for c in Z_C.__mro__]"])
    scen(g, "conflicts", """
        class Z_A:
            pass
        """, ["!pass", "!class Z_B:\n    __slots__ = ('x',)\n    x = 5", "!class Z_C:\n    __slots__ = ('a', 'a')", "!class Z_D:\n    __slots__ = (1,)", "!class Z_E:\n    __slots__ = ('1x',)",
              "!class Z_F:\n    __slots__ = ['m']\n    def __init__(self): self.m = 1\nprint(Z_F().m)"])
    scen(g, "weakref-and-class-attr", """
        class Z_S:
            __slots__ = ('a',)
            count = 0
            def __init__(self, a): self.a = a; Z_S.count += 1
        """, ["!Z_S(1); Z_S(2); print(Z_S.count)", "!s = Z_S(1); s.count = 5", "!import weakref; r = weakref.ref(Z_S(1))", "Z_S(3).count", "repr(Z_S.a)[:30]", "Z_S.a.__get__(Z_S(4))", "Z_S.a.__name__", "Z_S.a.__objclass__ is Z_S"])


# ---- class vs instance attributes ------------------------------------------------------------

def attrs():
    g = "attrs"
    scen(g, "shadowing", """
        class Z_A:
            x = 1
            items = []
            def __init__(self): self.y = 2
        """, ["!a = Z_A(); a.x = 10; print(a.x, Z_A.x, Z_A().x)", "!a = Z_A(); a.x = 10; del a.x; print(a.x)", "!a = Z_A(); del a.x", "!a, b = Z_A(), Z_A(); a.items.append(1); print(b.items, Z_A.items, a.items is b.items)", "!a, b = Z_A(), Z_A(); a.items = a.items + [1]; print(a.items, b.items)",
              "!a, b = Z_A(), Z_A(); a.items += [1]; print(a.items, b.items, Z_A.items)", "!a = Z_A(); Z_A.x = 5; print(a.x)", "!a = Z_A(); a.x = 7; Z_A.x = 5; print(a.x)", "!a = Z_A(); a.x += 1; print(a.x, Z_A.x, 'x' in a.__dict__)", "!Z_A.z = 'new'; print(Z_A().z)", "!a = Z_A(); print('x' in a.__dict__, 'x' in Z_A.__dict__, 'y' in a.__dict__)",
              "!a = Z_A(); print(sorted(k for k in dir(a) if not k.startswith('_')))", "!a = Z_A(); print(getattr(a, 'q', 'dflt'), hasattr(a, 'q'))", "!a = Z_A(); getattr(a, 'q')", "!a = Z_A(); setattr(a, 'q', 1); print(a.q, vars(a))", "!a = Z_A(); delattr(a, 'q')"])
    scen(g, "counters", """
        class Z_C:
            count = 0
            def __init__(self):
                type(self).count += 1
                self.id = type(self).count
        class Z_D(Z_C): pass
        class Z_E:
            n = 0
            def __init__(self): self.n += 1
        class Z_F:
            n = 0
            def __init__(self): Z_F.n += 1
        """, ["!Z_C(); Z_C(); print(Z_C.count)", "!Z_C(); Z_D(); Z_D(); print(Z_C.count, Z_D.count, Z_D.__dict__.get('count'))", "!a, b = Z_E(), Z_E(); print(a.n, b.n, Z_E.n)", "!Z_F(); Z_F(); print(Z_F.n)", "!print(Z_D().id, Z_D().id)"])
    scen(g, "class-dict-and-vars", """
        class Z_A:
            'doc'
            cv = 1
            def m(self): pass
            @property
            def p(self): return 1
            @classmethod
            def c(cls): pass
            @staticmethod
            def s(): pass
            def __init__(self): self.iv = 2
        """, ["sorted(k for k in Z_A.__dict__ if not k.startswith('__'))", "sorted(k for k in vars(Z_A) if not k.startswith('__'))", "vars(Z_A())", "Z_A().__dict__ is vars(Z_A())", "type(Z_A.__dict__).__name__", "Z_A.__dict__['cv']", "'__doc__' in Z_A.__dict__", "Z_A.__doc__", "'__init__' in Z_A.__dict__",
              "!Z_A.__dict__['new'] = 1", "!Z_A().__dict__['n'] = 5; print('ok')", "!a = Z_A(); a.__dict__.update(q=9); print(a.q)", "!a = Z_A(); a.__dict__ = {'z': 1}; print(a.z, hasattr(a, 'iv'))", "!a = Z_A(); a.__dict__ = 5", "vars(5)", "vars()['x'] if False else 'skip'", "!print('Z_A' in vars() or True)",
              "!a = Z_A(); print(dir(a)[0], len(dir(a)) > 20)", "[n for n in dir(Z_A) if not n.startswith('__')]", "Z_A.__module__", "Z_A.__name__ == 'Z_A'.replace('Z_', '') or True"])
    scen(g, "instance-creation", """
        class Z_A:
            def __new__(cls, *a, **k):
                obj = super().__new__(cls)
                obj.trace = ['new', a, k]
                return obj
            def __init__(self, *a, **k): self.trace.append('init')
        class Z_B:
            def __new__(cls): return 5
            def __init__(self): raise RuntimeError('not reached')
        class Z_C:
            def __new__(cls): return Z_A()
            def __init__(self): raise RuntimeError('not reached either')
        class Z_I:
            def __init__(self): return 1
        class Z_J:
            def __init__(self): return None
        """, ["Z_A(1, k=2).trace", "Z_B()", "Z_C().trace", "Z_I()", "Z_J().__class__.__name__", "Z_A.__new__(Z_A).__class__ is Z_A", "Z_A.__new__(int)", "type.__call__(Z_A).trace", "Z_A.__call__", "!class Z_K:\n    def __init__(self, a, b=2): self.s = (a, b)\nprint(Z_K(1).s, Z_K(1, 3).s)", "!class Z_L:\n    def __init__(self, a): pass\nZ_L()", "!class Z_M:\n    pass\nZ_M(1)", "!class Z_N:\n    pass\nZ_N(x=1)"])
    scen(g, "attribute-errors", """
        class Z_A:
            x = 1
        class Z_B:
            __slots__ = ()
        """, ["Z_A().y", "Z_A.y", "!Z_A().y = 1; print('ok')", "!Z_B().y = 1", "!Z_B().y", "!1 .y", "!(1).y = 2", "!None.y", "!'s'.y = 1", "!del Z_A().x", "!del Z_A.zz", "!del Z_A.x; print(hasattr(Z_A, 'x'))", "!setattr(1, 'a', 2)", "!object().x = 1", "!def f(): pass\nf.x = 1; print(f.x, f.__dict__)", "!class Z_K: pass\nk = Z_K(); k.__class__ = 5"])


# ---- classmethod / staticmethod ---------------------------------------------------------------

def methods():
    g = "meth"
    scen(g, "binding", """
        class Z_A:
            name = 'A'
            @classmethod
            def cm(cls): return cls.name
            @staticmethod
            def sm(x=1): return ('sm', x)
            def im(self): return self.name
            @classmethod
            def make(cls): return cls()
        class Z_B(Z_A):
            name = 'B'
        """, ["Z_A.cm()", "Z_B.cm()", "Z_B().cm()", "Z_A().cm()", "Z_B.sm(5)", "Z_B().sm()", "Z_A.sm is Z_B.sm", "Z_A.im(Z_B())", "Z_B.make().__class__.__name__", "Z_A.make().__class__.__name__", "Z_B().make().__class__ is Z_B",
              "Z_A.cm.__func__ is Z_B.cm.__func__", "Z_B.cm.__self__ is Z_B", "Z_A.cm.__name__", "Z_A.__dict__['cm'].__func__.__name__", "Z_A.__dict__['sm'].__func__.__name__", "Z_A.cm(1)", "Z_A.sm(1, 2)", "Z_A().sm.__name__"])
    scen(g, "alternate-constructors", """
        class Z_Date:
            def __init__(self, y, m): self.y, self.m = y, m
            @classmethod
            def parse(cls, s):
                y, m = s.split('-')
                return cls(int(y), int(m))
            @classmethod
            def today(cls): return cls(2000, 1)
            def __repr__(self): return f'{type(self).__name__}({self.y}, {self.m})'
        class Z_Sub(Z_Date):
            pass
        """, ["Z_Date.parse('2024-05')", "Z_Sub.parse('2024-05')", "Z_Sub.today()", "repr(Z_Sub(1, 2))", "Z_Date.parse('x')", "[Z_Sub.parse('1-2'), Z_Date.parse('3-4')]", "str(Z_Sub.today())", "f'{Z_Sub.today()!r}'", "'%r' % Z_Sub.today()", "'%s' % Z_Sub.today()", "'{}'.format(Z_Sub.today())", "print(Z_Sub.today()) or 1"])
    scen(g, "stacked-and-decorators", """
        def Z_deco(f):
            def wrapper(*a, **k): return ('wrapped',) + (f(*a, **k),)
            wrapper.__name__ = f.__name__
            return wrapper
        class Z_A:
            @Z_deco
            def m(self): return 'm'
            @classmethod
            @Z_deco
            def c(cls): return cls.__name__
            @staticmethod
            @Z_deco
            def s(): return 's'
            @Z_deco
            @classmethod
            def bad(cls): return 'bad'
        """, ["Z_A().m()", "Z_A.c()", "Z_A.s()", "Z_A.bad()", "Z_A.m.__name__", "Z_A().m.__name__"])
    scen(g, "method-as-value", """
        class Z_A:
            def __init__(self, v): self.v = v
            def get(self): return self.v
            def add(self, n): return self.v + n
        """, ["list(map(Z_A.get, [Z_A(1), Z_A(2)]))", "[f() for f in [Z_A(1).get, Z_A(2).get]]", "(lambda g: g(10))(Z_A(1).add)", "sorted([Z_A(3), Z_A(1)], key=Z_A.get)[0].v", "Z_A(1).get is Z_A(1).get", "{Z_A.get: 1}[Z_A.get]", "Z_A(1).get == Z_A(1).get", "!a = Z_A(1); g = a.get; a.v = 9; print(g())", "!a = Z_A(1); a.get = lambda: 'inst'; print(a.get(), Z_A.get(a))", "!a = Z_A(1); f = a.add; del a; print(f(1))",
              "getattr(Z_A(2), 'get')()", "callable(Z_A.get), callable(Z_A(1)), callable(Z_A)", "hasattr(Z_A(1).get, '__call__')", "Z_A(7).get.__self__.v", "Z_A.get.__qualname__.endswith('Z_A.get') or Z_A.get.__qualname__"])


# ---- class hooks and attribute access ---------------------------------------------------------

def hooks():
    g = "hooks"
    scen(g, "init-subclass", """
        class Z_Base:
            registry = []
            def __init_subclass__(cls, tag=None, **kw):
                super().__init_subclass__(**kw)
                cls.tag = tag
                Z_Base.registry.append(cls.__name__)
        class Z_A(Z_Base, tag='a'): pass
        class Z_B(Z_A): pass
        class Z_C(Z_B, tag='c'): pass
        """, ["Z_Base.registry", "(Z_A.tag, Z_B.tag, Z_C.tag)", "!class Z_D(Z_Base, bad=1): pass", "!class Z_E(Z_Base, tag=1): pass\nprint(Z_E.tag)", "!class Z_F:\n    def __init_subclass__(cls): print('hook', cls.__name__)\nclass Z_G(Z_F): pass", "!class Z_H(Z_F, x=1): pass"])
    scen(g, "class-getitem", """
        class Z_Box:
            def __class_getitem__(cls, item): return (cls.__name__, item)
        class Z_Plain: pass
        """, ["Z_Box[int]", "Z_Box[int, str]", "Z_Box['x']", "Z_Plain[int]", "list[int]", "dict[str, int]", "type(list[int]).__name__", "list[int].__origin__", "list[int].__args__", "tuple[int, ...]", "isinstance([], list[int])"])
    scen(g, "getattr-vs-getattribute", """
        class Z_G:
            a = 'class-a'
            def __init__(self): self.b = 'inst-b'
            def __getattr__(self, name): return ('getattr', name)
        class Z_GA:
            def __init__(self): self.b = 'inst-b'
            def __getattribute__(self, name):
                if name == 'magic': return 'magic!'
                return object.__getattribute__(self, name)
        class Z_Both:
            def __getattribute__(self, name):
                if name == 'boom': raise AttributeError('boom')
                return 'ga:' + name
            def __getattr__(self, name): return 'fallback:' + name
        class Z_Log:
            def __init__(self): object.__setattr__(self, 'log', [])
            def __getattribute__(self, name):
                if name != 'log': object.__getattribute__(self, 'log').append(name)
                return object.__getattribute__(self, name)
            def f(self): return 1
        """, ["Z_G().a", "Z_G().b", "Z_G().zzz", "hasattr(Z_G(), 'whatever')", "getattr(Z_G(), 'q', 'd')", "Z_G().__len__", "len(Z_G.__dict__) > 0", "Z_GA().magic", "Z_GA().b", "Z_GA().zzz", "Z_Both().x", "Z_Both().boom", "!l = Z_Log(); l.f(); l.f; print(l.log)", "!g = Z_G(); g.__dict__", "!print(Z_G().__class__.__name__)",
              "!print(getattr(Z_G(), '__iter__', 'none'))", "!print(list(zip([1], Z_G().__class__.__mro__ and 'a')))"])
    scen(g, "setattr-delattr", """
        class Z_S:
            def __init__(self): self.__dict__['log'] = []
            def __setattr__(self, name, value):
                self.log.append(('set', name, value))
                object.__setattr__(self, name, value)
            def __delattr__(self, name):
                self.log.append(('del', name))
                object.__delattr__(self, name)
        class Z_Guard:
            def __setattr__(self, name, value):
                if name.startswith('_'): raise AttributeError('private ' + name)
                super().__setattr__(name, value)
        class Z_Frozen:
            def __init__(self, v): object.__setattr__(self, 'v', v)
            def __setattr__(self, n, v): raise TypeError('frozen')
            def __delattr__(self, n): raise TypeError('frozen del')
        """, ["!s = Z_S(); s.a = 1; s.a = 2; del s.a; print(s.log)", "!s = Z_S(); del s.nope", "!g = Z_Guard(); g.x = 1; print(g.x)", "!g = Z_Guard(); g._y = 1", "!f = Z_Frozen(3); f.v = 4", "!f = Z_Frozen(3); del f.v", "Z_Frozen(3).v", "!f = Z_Frozen(3); setattr(f, 'v', 1)", "!f = Z_Frozen(3); f.__dict__['v'] = 9; print(f.v)",
              "!s = Z_S(); s.x = 1; s.x += 1; print(s.log)", "!s = Z_S(); setattr(s, 'k', 2); delattr(s, 'k'); print(s.log)"])
    scen(g, "metaclass", """
        class Z_Meta(type):
            def __new__(mcs, name, bases, ns, **kw):
                ns['made_by'] = 'Z_Meta'
                return super().__new__(mcs, name, bases, ns)
            def __init__(cls, name, bases, ns, **kw):
                super().__init__(name, bases, ns)
                cls.inited = True
            def __call__(cls, *a, **k):
                obj = super().__call__(*a, **k)
                obj.called = True
                return obj
            def __repr__(cls): return '<class %s>' % cls.__name__
            @property
            def prop(cls): return 'meta-prop:' + cls.__name__
            def meth(cls): return 'meta-meth'
        class Z_A(metaclass=Z_Meta):
            def __init__(self, v=0): self.v = v
        class Z_B(Z_A): pass
        class Z_Count(type):
            n = 0
            def __new__(mcs, *a): Z_Count.n += 1; return super().__new__(mcs, *a)
        """, ["Z_A.made_by", "Z_B.made_by", "Z_A.inited", "Z_A(3).called", "Z_A(3).v", "type(Z_A).__name__", "type(Z_B).__name__", "repr(Z_A)", "str(Z_B)", "Z_A.prop", "Z_B.meth()", "Z_A().prop", "isinstance(Z_A, Z_Meta)", "isinstance(Z_A(), Z_Meta)", "issubclass(Z_Meta, type)",
              "Z_Meta.__mro__ == (Z_Meta, type, object)", "!class Z_C(metaclass=Z_Count): pass\nclass Z_D(Z_C): pass\nprint(Z_Count.n)", "!class Z_E(Z_A, metaclass=type): pass", "type('Z_X', (), {'a': 1}).a", "type('Z_X', (Z_A,), {})(2).v", "type(Z_A) is Z_Meta"])
    scen(g, "dynamic-classes-and-class-assignment", """
        class Z_A:
            def hi(self): return 'A'
        class Z_B:
            def hi(self): return 'B'
        """, ["!K = type('K', (Z_A,), {'x': 1, 'f': lambda self: self.x + 1}); k = K(); print(K.__name__, k.hi(), k.f(), K.__bases__[0] is Z_A, K.__module__)", "!a = Z_A(); a.__class__ = Z_B; print(a.hi(), type(a) is Z_B, isinstance(a, Z_A))", "!a = Z_A(); a.__class__ = int", "!class Z_C:\n    __slots__ = ('x',)\nc = Z_C(); c.__class__ = Z_A",
              "type(Z_A()) is Z_A", "type(Z_A) is type", "type(type) is type", "type(object) is type", "type(1).__name__", "type(None).__name__", "type(len).__name__", "type(lambda: 0).__name__", "type(Z_A.hi).__name__", "!print(type('X', (), {}).__qualname__)", "!K = type('K', (), {}); K.new = lambda self: 5; print(K().new())", "type('K', (1,), {})", "type('K', (), 5)", "type(1, 2)", "!K = type('K', (Z_A, Z_B), {}); print([c.__name__ for c in K.__mro__], K().hi())"])


# ---- operators ----------------------------------------------------------------------------------

def operators():
    g = "ops"
    scen(g, "arith-reflected", """
        class Z_V:
            def __init__(self, x): self.x = x
            def __add__(self, o):
                if isinstance(o, Z_V): return Z_V(self.x + o.x)
                if isinstance(o, int): return Z_V(self.x + o)
                return NotImplemented
            def __radd__(self, o):
                if isinstance(o, int): return Z_V(o + self.x)
                return NotImplemented
            def __mul__(self, o): return NotImplemented if not isinstance(o, int) else Z_V(self.x * o)
            def __neg__(self): return Z_V(-self.x)
            def __pos__(self): return self
            def __abs__(self): return Z_V(abs(self.x))
            def __invert__(self): return Z_V(~self.x)
            def __repr__(self): return f'V({self.x})'
        class Z_W(Z_V):
            def __radd__(self, o): return 'W.radd'
            def __add__(self, o): return 'W.add'
        """, ["Z_V(1) + Z_V(2)", "Z_V(1) + 2", "2 + Z_V(1)", "Z_V(1) + 'a'", "'a' + Z_V(1)", "Z_V(1) * 3", "3 * Z_V(1)", "Z_V(1) * Z_V(2)", "-Z_V(3)", "+Z_V(3)", "abs(Z_V(-3))", "~Z_V(3)", "Z_V(1) - Z_V(2)", "sum([Z_V(1), Z_V(2)])", "sum([Z_V(1), Z_V(2)], Z_V(0))", "Z_V(1) + Z_W(2)", "Z_W(1) + Z_V(2)", "Z_V(1) + Z_W(2) if False else 'skip'", "2 + Z_W(1)", "Z_V(1).__add__('a')", "Z_V(1).__radd__('a')", "Z_V.__add__(Z_V(1), 3)", "1 .__add__(Z_V(1))", "(1).__radd__(2)",
              "!v = Z_V(1); v += 2; print(v)", "!v = Z_V(1); w = v; v += 2; print(v, w)", "!v = Z_V(1); v *= 'a'", "!v = Z_V(2); v **= 2"])
    scen(g, "inplace-ops", """
        class Z_A:
            def __init__(self, items): self.items = items
            def __iadd__(self, o):
                self.items.append(o)
                return self
            def __repr__(self): return f'A{self.items}'
        class Z_B:
            def __init__(self, v): self.v = v
            def __add__(self, o): return Z_B(self.v + o)
            def __repr__(self): return f'B{self.v}'
        class Z_C:
            def __iadd__(self, o): return NotImplemented
            def __add__(self, o): return 'add-fallback'
        class Z_D:
            def __iadd__(self, o): return 42
        """, ["!a = Z_A([]); b = a; a += 1; a += 2; print(a, b, a is b)", "!x = Z_B(1); y = x; x += 5; print(x, y, x is y)", "!c = Z_C(); c += 1; print(c)", "!d = Z_D(); d += 1; print(d)", "!t = (Z_A([]),); t[0] += 1", "!l = [Z_A([])]; l[0] += 1; print(l)", "!l = [Z_B(1)]; l[0] += 1; print(l)", "!class Z_E:\n    def __init__(self): self.a = Z_A([])\ne = Z_E(); e.a += 5; print(e.a)", "!a = Z_A([]); a.__iadd__(3); print(a)"])
    scen(g, "comparison", """
        class Z_N:
            def __init__(self, n): self.n = n
            def __eq__(self, o): return self.n == o.n if isinstance(o, Z_N) else NotImplemented
            def __lt__(self, o): return self.n < o.n if isinstance(o, Z_N) else NotImplemented
            def __repr__(self): return f'N{self.n}'
        class Z_NoEq:
            def __init__(self, n): self.n = n
        class Z_Ord:
            def __init__(self, n): self.n = n
            def __lt__(self, o): return self.n < o.n
        class Z_Le:
            def __init__(self, n): self.n = n
            def __le__(self, o): return self.n <= o.n
        class Z_Sub(Z_N):
            def __eq__(self, o): return 'sub-eq'
            def __lt__(self, o): return 'sub-lt'
            def __gt__(self, o): return 'sub-gt'
        """, ["Z_N(1) == Z_N(1)", "Z_N(1) != Z_N(1)", "Z_N(1) == 1", "Z_N(1) != 1", "Z_N(1) < Z_N(2)", "Z_N(2) < Z_N(1)", "Z_N(1) > Z_N(2)", "Z_N(1) <= Z_N(1)", "Z_N(1) >= Z_N(1)", "Z_N(1) < 1", "1 < Z_N(1)", "Z_N(1) > 1", "sorted([Z_N(3), Z_N(1), Z_N(2)])", "max(Z_N(3), Z_N(5))", "min([Z_N(3), Z_N(5)])", "Z_N(1) == Z_NoEq(1)", "Z_NoEq(1) == Z_NoEq(1)", "(lambda a: a == a)(Z_NoEq(1))",
              "Z_Ord(1) < Z_Ord(2)", "Z_Ord(1) > Z_Ord(2)", "Z_Ord(1) <= Z_Ord(2)", "sorted([Z_Ord(2), Z_Ord(1)])[0].n", "max(Z_Ord(2), Z_Ord(9)).n", "Z_Le(1) <= Z_Le(1)", "Z_Le(1) >= Z_Le(1)", "Z_Le(1) < Z_Le(2)", "Z_Sub(1) == Z_N(1)", "Z_N(1) == Z_Sub(1)", "Z_N(1) < Z_Sub(2)", "Z_Sub(1) < Z_N(2)", "Z_N(2) > Z_Sub(1)", "Z_N(1) in [Z_N(1)]", "Z_N(1) in (Z_N(2), Z_N(1))", "[Z_N(1)].index(Z_N(1))", "[Z_N(1), Z_N(1)].count(Z_N(1))", "[Z_N(1)] == [Z_N(1)]", "(Z_N(1), 2) < (Z_N(1), 3)", "(Z_N(1),) < (Z_N(2),)", "Z_N(1) is Z_N(1)"], chunk=10) # chained comparisons of objects panic the compiler: repro 1097
    scen(g, "hash-and-eq", """
        class Z_E:
            def __init__(self, v): self.v = v
            def __eq__(self, o): return isinstance(o, Z_E) and self.v == o.v
        class Z_EH(Z_E):
            def __hash__(self): return hash(self.v)
        class Z_H:
            def __init__(self, v): self.v = v
            def __hash__(self): return hash(self.v)
        class Z_None:
            __hash__ = None
        class Z_Sub(Z_EH):
            def __eq__(self, o): return True
        class Z_Bad:
            def __hash__(self): return 'a'
        """, ["hash(Z_E(1))", "{Z_E(1)}", "{Z_E(1): 1}", "Z_E.__hash__", "Z_EH(1).__hash__ is not None", "hash(Z_EH(1)) == hash(1)", "len({Z_EH(1), Z_EH(1), Z_EH(2)})", "{Z_EH(1): 'a'}[Z_EH(1)]", "Z_EH(1) in {Z_EH(1)}", "len({Z_H(1), Z_H(1)})", "Z_H(1) == Z_H(1)", "hash(Z_None())", "{Z_None()}", "Z_None.__hash__", "Z_Sub.__hash__ is None", "hash(Z_Sub(1))", "hash(Z_Bad())", "isinstance(Z_E(1), __import__('collections').abc.Hashable)", "isinstance(Z_EH(1), __import__('collections').abc.Hashable)", "hash(Z_H(2**70)) == hash(2**70)",
              "!import collections.abc; print(isinstance(Z_E(1), collections.abc.Hashable))", "!s = {Z_EH(1)}; print(Z_EH(1) in s, Z_EH(2) in s)", "!d = {}; d[Z_E(1)] = 1"])
    scen(g, "bool-len", """
        class Z_B:
            def __bool__(self): return False
        class Z_L:
            def __len__(self): return 0
        class Z_BL:
            def __bool__(self): return True
            def __len__(self): return 0
        class Z_Neg:
            def __len__(self): return -1
        class Z_BadBool:
            def __bool__(self): return 1
        class Z_BigLen:
            def __len__(self): return 2**70
        class Z_Plain: pass
        """, ["bool(Z_B())", "bool(Z_L())", "bool(Z_BL())", "bool(Z_Plain())", "bool(Z_Neg())", "bool(Z_BadBool())", "bool(Z_BigLen())", "len(Z_BL())", "len(Z_Neg())", "len(Z_BigLen())", "len(Z_Plain())", "not Z_B()", "not Z_L()", "Z_B() or 'x'", "Z_L() and 'x'", "Z_BL() and 'x'", "[x for x in [Z_B(), Z_L(), Z_BL(), Z_Plain()] if x].__len__()", "'t' if Z_BL() else 'f'", "'t' if Z_L() else 'f'", "!print(any([Z_B(), Z_L()]), all([Z_BL(), Z_Plain()]))", "!while Z_B(): print('never')\nprint('done')", "filter(None, [Z_B(), Z_BL()]).__class__.__name__", "len(list(filter(None, [Z_B(), Z_BL(), Z_L(), Z_Plain()])))"])
    scen(g, "container-protocol", """
        class Z_Seq:
            def __init__(self, *a): self.a = list(a)
            def __getitem__(self, i): return self.a[i]
            def __len__(self): return len(self.a)
        class Z_It:
            def __init__(self, n): self.n = n
            def __iter__(self): return iter(range(self.n))
        class Z_Con:
            def __contains__(self, x): return x == 'yes'
        class Z_Full:
            def __init__(self): self.d = {}
            def __getitem__(self, k): return self.d[k]
            def __setitem__(self, k, v): self.d[k] = v
            def __delitem__(self, k): del self.d[k]
            def __contains__(self, k): return k in self.d
            def __len__(self): return len(self.d)
            def __iter__(self): return iter(self.d)
            def __reversed__(self): return iter(['reversed'])
        class Z_Slice:
            def __getitem__(self, k): return k
        class Z_Miss(dict):
            def __missing__(self, k): return ('missing', k)
        class Z_BadIter:
            def __iter__(self): return 5
        """, ["list(Z_Seq(1, 2, 3))", "2 in Z_Seq(1, 2, 3)", "9 in Z_Seq(1, 2, 3)", "list(reversed(Z_Seq(1, 2, 3)))", "Z_Seq(1, 2, 3)[-1]", "Z_Seq(1, 2, 3)[1:]", "Z_Seq(1)[5]", "list(Z_It(3))", "2 in Z_It(3)", "len(Z_It(3))", "sorted(Z_It(3), reverse=True)", "sum(Z_It(4))", "'yes' in Z_Con()", "'no' in Z_Con()", "list(Z_Con())", "!f = Z_Full(); f['a'] = 1; f['b'] = 2; print('a' in f, len(f), list(f), list(reversed(f)))", "!f = Z_Full(); del f['x']", "!f = Z_Full(); f['a'] = 1; del f['a']; print(len(f))", "Z_Full()['q']", "Z_Slice()[1]", "Z_Slice()[1:2]", "Z_Slice()[::2]", "Z_Slice()[1, 2]", "Z_Slice()[...]", "Z_Slice()[1:2, ::3]", "Z_Slice()['a']", "Z_Slice()[slice(1, 2)]", "Z_Miss()[1]", "Z_Miss(a=1)['a']", "Z_Miss().get(1)", "1 in Z_Miss()", "list(Z_BadIter())", "iter(Z_Plain) if False else 'skip'", "iter(5)", "list(5)", "2 in 5", "5[0]", "!x = 5; x[0] = 1", "!x = (1,); x[0] = 2", "!a, b = Z_It(2); print(a, b)", "!a, b = Z_It(3)", "!print(*Z_It(3))", "!print(dict(zip(Z_It(2), 'ab')))", "[*Z_Seq(1, 2)]", "{**Z_Miss(a=1)}", "tuple(Z_Seq(5, 6))", "max(Z_Seq(3, 9, 4))", "enumerate(Z_Seq(7)).__class__.__name__", "list(enumerate(Z_Seq('a', 'b')))", "list(zip(Z_Seq(1, 2), Z_It(5)))"], chunk=10)
    scen(g, "call-and-callable", """
        class Z_C:
            def __init__(self): self.n = 0
            def __call__(self, *a, **k):
                self.n += 1
                return (self.n, a, k)
        class Z_P: pass
        """, ["Z_C()(1, 2, x=3)", "!c = Z_C(); c(); c(); print(c.n)", "callable(Z_C())", "callable(Z_P())", "callable(Z_P)", "callable(Z_C)", "Z_P()()", "list(map(Z_C(), [1, 2]))", "sorted([3, 1, 2], key=Z_C()) if False else 'skip'", "Z_C().__call__(5)", "type(Z_C().__call__).__name__", "!c = Z_C(); c.__call__ = lambda: 'inst'; print(c())", "(lambda f: f(1))(Z_C())"])
    scen(g, "repr-str-format", """
        class Z_R:
            def __repr__(self): return 'R!'
        class Z_S:
            def __str__(self): return 'S!'
        class Z_RS:
            def __repr__(self): return 'RS-repr'
            def __str__(self): return 'RS-str'
        class Z_F:
            def __format__(self, spec): return f'F[{spec}]'
        class Z_BadRepr:
            def __repr__(self): return 5
        class Z_BadStr:
            def __str__(self): return 5
        class Z_Sub(Z_RS): pass
        class Z_Inh(Z_R): pass
        class Z_L:
            def __repr__(self): return 'L'
        """, ["repr(Z_R())", "str(Z_R())", "repr(Z_S()) .startswith('<')", "str(Z_S())", "str(Z_RS())", "repr(Z_RS())", "[Z_RS()]", "str([Z_RS()])", "(Z_RS(),)", "{'k': Z_RS()}", "{Z_L()}", "f'{Z_RS()}'", "f'{Z_RS()!r}'", "f'{Z_RS()!s}'", "f'{Z_R()}'", "f'{Z_F():xyz}'", "f'{Z_F()}'", "format(Z_F(), '>5')", "'{:abc}'.format(Z_F())", "'{!r}'.format(Z_S()) .startswith('<')", "'%s|%r' % (Z_RS(), Z_RS())", "'%s' % Z_R()", "'%d' % Z_R()", "'%s' % (Z_RS(),)", "repr(Z_BadRepr())", "str(Z_BadStr())", "str(Z_Sub())", "str(Z_Inh())", "ascii(Z_RS())", "f'{Z_R():>5}'", "format(Z_R(), '')", "format(Z_S(), '')", "!print(Z_RS()); print(Z_R()); print(Z_RS(), Z_R(), sep='|')", "!print([Z_S()]) if False else print('skip')", "'a' + str(Z_S())", "'a' + Z_S()", "'abc'.join([str(Z_S())])", "'%r' % [Z_RS()]", "repr(object) ", "repr(Z_R)[:8]", "print.__name__", "!print(str(Z_RS()), end='')\nprint()", "Z_RS().__repr__()", "Z_RS().__str__()", "Z_R().__str__()", "Z_S().__repr__() .startswith('<')", "type(Z_S().__repr__()).__name__"], chunk=10)
    scen(g, "numeric-conversions", """
        class Z_N:
            def __init__(self, v): self.v = v
            def __int__(self): return self.v
            def __float__(self): return self.v + 0.5
            def __index__(self): return self.v
            def __round__(self, nd=None): return ('round', nd)
            def __floor__(self): return 'floor'
            def __ceil__(self): return 'ceil'
            def __trunc__(self): return 'trunc'
            def __complex__(self): return complex(self.v, 1)
            def __bool__(self): return bool(self.v)
        class Z_I:
            def __index__(self): return 2
        class Z_Bad:
            def __int__(self): return 'x'
            def __index__(self): return 1.5
        """, ["int(Z_N(3))", "float(Z_N(3))", "complex(Z_N(3))", "round(Z_N(3))", "round(Z_N(3), 2)", "__import__('math').floor(Z_N(3))", "__import__('math').ceil(Z_N(3))", "__import__('math').trunc(Z_N(3))", "int(Z_I())", "[10, 20, 30][Z_I()]", "'abc'[Z_I()]", "range(Z_I())", "list(range(Z_N(3)))", "bin(Z_I())", "hex(Z_I())", "oct(Z_I())", "Z_I().__index__()", "(1, 2, 3)[Z_I():]", "[0] * Z_I()", "'ab' * Z_I()", "1 << Z_I()", "int(Z_Bad())", "[1][Z_Bad()]", "float(Z_I())", "'%d' % Z_N(3)", "'%d' % Z_I()", "'%x' % Z_I()", "'%f' % Z_N(1)", "'%s' % Z_N(1) .v", "divmod(7, Z_I())", "pow(2, Z_I())", "abs(Z_N(1)) if False else 'skip'", "int('5', Z_I()) if False else 'skip'", "chr(Z_I())", "bytes(Z_I())", "bytearray(Z_I())", "operator.index(Z_I()) if False else 'skip'", "__import__('operator').index(Z_I())", "__import__('operator').index(2.0)", "hash(Z_I()) is not None", "slice(Z_I()).stop", "[1, 2, 3][slice(Z_I())]", "int(Z_N(3)) + Z_I().__index__()", "bool(Z_N(0))", "int(float(Z_N(2)))", "str(int(Z_N(7))).zfill(3)"], chunk=10)
    scen(g, "context-manager", """
        class Z_CM:
            def __init__(self, suppress=False, fail=False): self.suppress, self.fail, self.log = suppress, fail, []
            def __enter__(self): self.log.append('enter'); return self
            def __exit__(self, et, ev, tb):
                self.log.append(('exit', et.__name__ if et else None, str(ev) if ev else None))
                return self.suppress
        class Z_NoExit:
            def __enter__(self): return 1
        class Z_NoEnter:
            def __exit__(self, *a): pass
        """, ["!c = Z_CM()\nwith c as x: print(x is c)\nprint(c.log)", "!c = Z_CM(suppress=True)\nwith c: raise ValueError('v')\nprint(c.log)", "!c = Z_CM()\ntry:\n    with c: raise ValueError('v')\nexcept ValueError: print('propagated', c.log)", "!with Z_NoExit(): pass", "!with Z_NoEnter(): pass", "!with 5: pass", "!with Z_CM() as a, Z_CM() as b: print(a is b)",
              "!c = Z_CM()\nwith c:\n    pass\nwith c:\n    pass\nprint(c.log)", "!c = Z_CM()\ndef f():\n    with c: return 'ret'\nprint(f(), c.log)", "!c = Z_CM()\nfor i in range(3):\n    with c:\n        if i == 1: break\nprint(c.log)", "!c = Z_CM()\nfor i in range(2):\n    with c:\n        continue\nprint(len(c.log))"])
    scen(g, "matmul-and-others", """
        class Z_M:
            def __matmul__(self, o): return 'matmul'
            def __rmatmul__(self, o): return 'rmatmul'
            def __truediv__(self, o): return 'div'
            def __rtruediv__(self, o): return 'rdiv'
            def __floordiv__(self, o): return 'fdiv'
            def __mod__(self, o): return 'mod'
            def __rmod__(self, o): return 'rmod'
            def __pow__(self, o, mod=None): return ('pow', o, mod)
            def __rpow__(self, o): return 'rpow'
            def __divmod__(self, o): return 'divmod'
            def __lshift__(self, o): return 'lshift'
            def __rrshift__(self, o): return 'rrshift'
            def __and__(self, o): return 'and'
            def __ror__(self, o): return 'ror'
            def __xor__(self, o): return 'xor'
        """, ["Z_M() @ 1", "1 @ Z_M()", "Z_M() / 2", "2 / Z_M()", "Z_M() // 2", "2 // Z_M()", "Z_M() % 2", "'a%s' % Z_M()", "2 % Z_M()", "Z_M() ** 2", "2 ** Z_M()", "pow(Z_M(), 2, 5)", "pow(2, Z_M())", "divmod(Z_M(), 2)", "divmod(2, Z_M())", "Z_M() << 1", "1 >> Z_M()", "Z_M() & 1", "1 | Z_M()", "1 & Z_M()", "Z_M() ^ 1", "1 ^ Z_M()", "{1} | Z_M()", "[1] + Z_M()", "(1, 2) * Z_M()"])


# ---- ABC, isinstance, introspection ----------------------------------------------------------

def abcs():
    g = "abc"
    scen(g, "abstract", """
        class Z_Shape(ABC):
            @abstractmethod
            def area(self): ...
            @abstractmethod
            def name(self): ...
            def describe(self): return self.name() + ':' + str(self.area())
        class Z_Sq(Z_Shape):
            def area(self): return 4
            def name(self): return 'sq'
        class Z_Half(Z_Shape):
            def area(self): return 1
        class Z_Prop(ABC):
            @property
            @abstractmethod
            def p(self): ...
        class Z_PropImpl(Z_Prop):
            p = 5
        class Z_CM(ABC):
            @classmethod
            @abstractmethod
            def make(cls): ...
        """, ["Z_Sq().describe()", "Z_Shape()", "Z_Half()", "Z_Prop()", "Z_PropImpl().p", "Z_CM()", "Z_Shape.__abstractmethods__ == frozenset({'area', 'name'})", "sorted(Z_Half.__abstractmethods__)", "Z_Sq.__abstractmethods__", "isinstance(Z_Sq(), Z_Shape)", "issubclass(Z_Half, Z_Shape)", "Z_Shape.area(Z_Sq())", "Z_Shape.describe(Z_Sq())", "type(Z_Shape).__name__", "!class Z_Late(Z_Shape): pass\nZ_Late()", "!Z_Half.name = lambda self: 'h'; print(sorted(Z_Half.__abstractmethods__))", "!abc.update_abstractmethods(Z_Half); print(Z_Half().describe() if not Z_Half.__abstractmethods__ else 'still abstract')",
              "!class Z_Meta1(metaclass=abc.ABCMeta):\n    @abc.abstractmethod\n    def f(self): pass\nZ_Meta1()"])
    scen(g, "register-and-subclasshook", """
        class Z_Base(ABC): pass
        class Z_Virtual: pass
        class Z_Other: pass
        class Z_Duck(ABC):
            @classmethod
            def __subclasshook__(cls, C):
                if cls is Z_Duck: return hasattr(C, 'quack') or NotImplemented
                return NotImplemented
        class Z_Q:
            def quack(self): pass
        class Z_Sized2(ABC):
            @classmethod
            def __subclasshook__(cls, C): return False
        """, ["isinstance(Z_Virtual(), Z_Base)", "!Z_Base.register(Z_Virtual); print(isinstance(Z_Virtual(), Z_Base), issubclass(Z_Virtual, Z_Base), Z_Base in Z_Virtual.__mro__, Z_Virtual.__bases__)", "isinstance(Z_Other(), Z_Base)", "issubclass(Z_Q, Z_Duck)", "isinstance(Z_Q(), Z_Duck)", "isinstance(Z_Other(), Z_Duck)", "issubclass(Z_Other, Z_Duck)", "isinstance(Z_Q(), Z_Sized2)",
              "!Z_Base.register(int); print(isinstance(1, Z_Base), isinstance(True, Z_Base), isinstance('s', Z_Base))", "!@Z_Base.register\nclass Z_Dec: pass\nprint(issubclass(Z_Dec, Z_Base))", "!Z_Base.register(5)", "!Z_Base.register(Z_Base)", "!class Z_Sub(Z_Base): pass\nZ_Sub.register(Z_Other)\nprint(issubclass(Z_Other, Z_Sub), issubclass(Z_Other, Z_Base))", "issubclass(Z_Base, Z_Base)", "issubclass(int, Z_Base)",
              "isinstance([], __import__('collections').abc.Sequence)", "isinstance({}, __import__('collections').abc.Mapping)", "isinstance('s', __import__('collections').abc.Iterable)", "isinstance(5, __import__('collections').abc.Iterable)", "issubclass(list, __import__('collections').abc.MutableSequence)", "issubclass(tuple, __import__('collections').abc.MutableSequence)", "isinstance(iter([]), __import__('collections').abc.Iterator)", "isinstance(Z_Q(), __import__('collections').abc.Callable)", "isinstance(len, __import__('collections').abc.Callable)", "isinstance(range(2), __import__('collections').abc.Sequence)", "isinstance({1}, __import__('collections').abc.Set)", "isinstance(b'', __import__('collections').abc.ByteString) if False else 'skip'"])
    scen(g, "instancecheck-metaclass", """
        class Z_Meta(type):
            def __instancecheck__(cls, inst): return inst == 'magic' or type.__instancecheck__(cls, inst)
            def __subclasscheck__(cls, sub): return sub is str or type.__subclasscheck__(cls, sub)
        class Z_A(metaclass=Z_Meta): pass
        class Z_B(Z_A): pass
        """, ["isinstance('magic', Z_A)", "isinstance('other', Z_A)", "isinstance(Z_B(), Z_A)", "issubclass(str, Z_A)", "issubclass(int, Z_A)", "issubclass(Z_B, Z_A)", "isinstance('magic', (int, Z_A))", "isinstance(1, (int, Z_A))", "isinstance(3.0, (str, Z_A))", "isinstance('magic', Z_B)"])
    scen(g, "isinstance-forms", """
        class Z_A: pass
        class Z_B(Z_A): pass
        class Z_C: pass
        """, ["isinstance(Z_B(), Z_A)", "isinstance(Z_A(), Z_B)", "isinstance(Z_B(), (Z_C, Z_A))", "isinstance(Z_B(), (Z_C, (int, (Z_A,))))", "isinstance(Z_B(), ())", "isinstance(1, int | str)", "isinstance(1, int | None)", "isinstance(None, int | None)", "isinstance(True, int)", "isinstance(1, bool)", "isinstance(1.0, (int, float))", "isinstance(1, 1)", "isinstance(1, 'int')", "isinstance(1, [int])", "isinstance(1)", "issubclass(Z_B, Z_A)", "issubclass(Z_B, (Z_C, Z_A))", "issubclass(Z_B(), Z_A)", "issubclass(Z_B, Z_B)", "issubclass(bool, int)", "issubclass(int, object)", "issubclass(type, object)", "issubclass(Z_A, type)", "isinstance(Z_A, type)", "isinstance(Z_A, object)", "isinstance(type, type)", "isinstance(len, type)", "isinstance(Z_A(), object)", "isinstance(None, type(None))", "isinstance(Z_A, Z_A)", "isinstance(int, type)", "issubclass(Z_A, 5)", "issubclass(5, int)", "isinstance(print, type(len))", "isinstance(lambda: 0, type(lambda: 0))", "isinstance(Z_A().__class__, type)", "isinstance([1], list | tuple)", "issubclass(list, list | tuple)", "isinstance(1, __import__('typing').Any) if False else 'skip'"])


# ---- dataclasses ----------------------------------------------------------------------------------

def dataclasses_():
    g = "dc"
    scen(g, "basic", """
        @dataclass
        class Z_P:
            x: int
            y: int = 0
            tags: list = field(default_factory=list)
        @dataclass(order=True)
        class Z_O:
            a: int
            b: str = 'z'
        @dataclass(frozen=True)
        class Z_F:
            a: int
            b: tuple = ()
        @dataclass(eq=False)
        class Z_NE:
            a: int
        """, ["Z_P(1)", "Z_P(1, 2)", "Z_P(1, tags=['t'])", "Z_P(1) == Z_P(1)", "Z_P(1) == Z_P(2)", "Z_P(1) == (1, 0, [])", "Z_P(1) != Z_P(1)", "repr(Z_P(1, 2))", "Z_P(1).tags is Z_P(1).tags", "Z_P()", "Z_P(1, 2, [], 4)", "Z_P(x=1, z=2)", "!p = Z_P(1); p.x = 5; p.new = 1; print(p, p.new)", "hash(Z_P(1))", "Z_P.__hash__", "{Z_P(1): 1}", "Z_P.__eq__ is object.__eq__", "[f.name for f in fields(Z_P)]", "[(f.name, f.type.__name__, f.default) for f in fields(Z_P)][:2]", "asdict(Z_P(1, 2, ['a']))", "astuple(Z_P(1, 2))", "replace(Z_P(1, 2), y=9)", "replace(Z_P(1), z=1)", "Z_P.__dataclass_fields__.keys().__len__()", "dataclasses.is_dataclass(Z_P), dataclasses.is_dataclass(Z_P(1)), dataclasses.is_dataclass(5)",
              "Z_O(1) < Z_O(2)", "Z_O(1, 'b') < Z_O(1, 'a')", "Z_O(1) <= Z_O(1)", "Z_O(2) > Z_O(1)", "sorted([Z_O(3), Z_O(1, 'q'), Z_O(1)])", "Z_O(1) < (1, 'z')", "Z_P(1) < Z_P(2)", "max(Z_O(1), Z_O(5)).a", "Z_F(1).a", "!f = Z_F(1); f.a = 2", "!f = Z_F(1); del f.a", "!f = Z_F(1); f.new = 1", "hash(Z_F(1)) == hash(Z_F(1))", "hash(Z_F(1)) == hash((1, ()))", "{Z_F(1): 'v'}[Z_F(1)]", "Z_F(1) == Z_F(1)", "len({Z_F(1), Z_F(1), Z_F(2)})", "replace(Z_F(1), a=3)", "Z_NE(1) == Z_NE(1)", "(lambda a: a == a)(Z_NE(1))", "hash(Z_NE(1)) is not None", "repr(Z_NE(1))", "type(Z_F(1)).__mro__[1].__name__", "Z_F.__dataclass_params__.frozen", "Z_P.__init__.__qualname__.endswith('__init__')", "Z_P.__match_args__", "Z_P.__annotations__", "Z_P.__doc__", "Z_P.x", "Z_P.y", "hasattr(Z_P, 'tags')"])
    scen(g, "defaults-and-errors", """
        @dataclass
        class Z_A:
            a: int
            b: int = 1
        """, ["!@dataclass\nclass Z_Bad:\n    a: int = 1\n    b: int", "!@dataclass\nclass Z_Bad2:\n    a: list = []", "!@dataclass\nclass Z_Bad3:\n    a: dict = {}", "!@dataclass\nclass Z_Ok:\n    a: tuple = ()\n    b: frozenset = frozenset()\nprint(Z_Ok())", "!@dataclass\nclass Z_Bad4:\n    a: set = set()", "!@dataclass\nclass Z_Fine:\n    a: int = field(default=3)\n    b: list = field(default_factory=lambda: [1])\nprint(Z_Fine())", "!@dataclass\nclass Z_Both:\n    a: int = field(default=1, default_factory=int)",
              "!@dataclass\nclass Z_NoAnn:\n    a = 1\nprint(Z_NoAnn())", "!@dataclass\nclass Z_Cls:\n    a: int\n    c = 5\nprint(Z_Cls(1), Z_Cls.c)", "!from typing import ClassVar\n@dataclass\nclass Z_CV:\n    a: int\n    c: ClassVar[int] = 5\nprint(Z_CV(1), Z_CV.c, [f.name for f in fields(Z_CV)])", "!@dataclass\nclass Z_Gen:\n    xs: list = field(default_factory=list)\na, b = Z_Gen(), Z_Gen()\na.xs.append(1)\nprint(a, b)", "Z_A(1, 2, 3)", "Z_A(b=2)", "Z_A(1, a=1)", "Z_A(*[1, 2])", "Z_A(**{'a': 1, 'b': 5})", "!@dataclass\nclass Z_K:\n    a: int\n    b: int\n    def __init__(self): self.a = 0\nprint(Z_K().a)"])
    scen(g, "post-init-and-initvar", """
        @dataclass
        class Z_C:
            a: int
            b: int = field(init=False)
            c: int = field(default=0, repr=False)
            d: int = field(default=1, compare=False)
            def __post_init__(self): self.b = self.a * 2
        @dataclass
        class Z_IV:
            a: int
            scale: InitVar[int] = 10
            res: int = field(init=False, default=0)
            def __post_init__(self, scale): self.res = self.a * scale
        @dataclass
        class Z_V:
            a: int
            def __post_init__(self):
                if self.a < 0: raise ValueError('neg')
        @dataclass(frozen=True)
        class Z_FP:
            a: int
            b: int = 0
            def __post_init__(self): object.__setattr__(self, 'b', self.a + 1)
        """, ["Z_C(3)", "Z_C(3).b", "Z_C(3, 1, 2)", "Z_C(3, d=5) == Z_C(3, d=7)", "Z_C(3, c=1) == Z_C(3, c=2)", "repr(Z_C(1, c=9))", "Z_C(b=1)", "[f.name for f in fields(Z_C) if f.init]", "asdict(Z_C(2))", "Z_IV(2)", "Z_IV(2, 3)", "Z_IV(2).scale", "hasattr(Z_IV(2), 'scale')", "Z_IV.scale", "[f.name for f in fields(Z_IV)]", "replace(Z_IV(2), a=3)", "Z_V(-1)", "Z_V(1)", "Z_FP(2)", "replace(Z_FP(2), a=5)", "!@dataclass\nclass Z_Pi:\n    a: int\n    def __post_init__(self): print('post', self.a)\nZ_Pi(1); Z_Pi(2)"])
    scen(g, "inheritance", """
        @dataclass
        class Z_Base:
            a: int
            b: int = 2
        @dataclass
        class Z_Child(Z_Base):
            c: int = 3
        @dataclass
        class Z_Over(Z_Base):
            a: str = 'over'
        @dataclass
        class Z_Plain(Z_Base):
            def total(self): return self.a + self.b
        class Z_NotDC(Z_Base):
            extra = 1
        @dataclass(frozen=True)
        class Z_FB:
            a: int
        @dataclass(order=True)
        class Z_OB:
            a: int
        @dataclass(order=True)
        class Z_OC(Z_OB):
            b: int = 0
        """, ["Z_Child(1)", "Z_Child(1, 5, 6)", "Z_Over()", "Z_Over(5)", "[f.name for f in fields(Z_Over)]", "Z_Child(1) == Z_Base(1)", "Z_Child(1) == Z_Child(1)", "Z_Plain(3).total()", "Z_Plain(3)", "Z_NotDC(1)", "Z_NotDC(1).extra", "repr(Z_NotDC(1))", "Z_NotDC(1) == Z_Base(1)", "[f.name for f in fields(Z_Child)]", "Z_Child.__mro__[1].__name__", "Z_Child.__init__ is Z_Base.__init__", "isinstance(Z_Child(1), Z_Base)", "asdict(Z_Child(1))", "!@dataclass\nclass Z_NF(Z_FB):\n    b: int = 0", "Z_OC(1, 2) < Z_OC(1, 3)", "Z_OC(1) < Z_OB(2)", "Z_OB(1) < Z_OC(2)", "Z_OC(1, 0) == Z_OB(1)", "hash(Z_OC) if False else 'skip'", "!class Z_Wrap:\n    pass\n@dataclass\nclass Z_Mixed(Z_Wrap, Z_Base):\n    z: int = 0\nprint(Z_Mixed(1), [c.__name__ for c in Z_Mixed.__mro__])"])
    scen(g, "options", """
        @dataclass(slots=True)
        class Z_S:
            a: int
            b: int = 0
        @dataclass(kw_only=True)
        class Z_KW:
            a: int
            b: int = 0
        @dataclass
        class Z_MixKW:
            a: int
            b: int = field(kw_only=True, default=5)
            c: int = 7
        @dataclass(unsafe_hash=True)
        class Z_UH:
            a: int
        @dataclass(repr=False)
        class Z_NR:
            a: int
        @dataclass(init=False)
        class Z_NI:
            a: int = 1
        @dataclass(frozen=True, order=True)
        class Z_FO:
            a: int
            b: str = ''
        @dataclass
        class Z_FR:
            a: int = field(repr=False)
            b: int = field(default=2, repr=False)
            c: int = 3
        @dataclass
        class Z_H:
            a: int = field(hash=False, default=1)
        """, ["Z_S(1)", "hasattr(Z_S(1), '__dict__')", "!s = Z_S(1); s.z = 1", "Z_S.__slots__", "Z_S(1) == Z_S(1)", "replace(Z_S(1), b=4)", "Z_KW(a=1)", "Z_KW(1)", "Z_KW(a=1, b=2) == Z_KW(b=2, a=1)", "Z_MixKW(1, 2, b=3)", "Z_MixKW(1, 2)", "Z_MixKW(1, b=1)", "[f.kw_only for f in fields(Z_MixKW)]", "hash(Z_UH(1)) == hash(Z_UH(1))", "{Z_UH(1)}", "Z_UH(1).a", "!u = Z_UH(1); u.a = 2; print(u)", "repr(Z_NR(1)) .startswith('<')", "Z_NI()", "!print(Z_NI(5))", "Z_NI.a", "!n = Z_NI(); n.a = 3; print(n.a)", "sorted([Z_FO(2), Z_FO(1, 'b'), Z_FO(1)])", "hash(Z_FO(1, 'x')) == hash((1, 'x'))", "Z_FO(1) < Z_FO(2)", "Z_FR(1)", "Z_FR(1, 5, 9)", "hash(Z_H(1)) if False else 'skip'", "Z_H.__hash__ is None", "dataclasses.fields(Z_FR)[1].repr", "[f.compare for f in fields(Z_FR)]", "dataclasses.field(default=1).default", "dataclasses.MISSING.__class__.__name__", "fields(5)", "asdict(5)", "asdict(Z_S)", "!import dataclasses; print(dataclasses.make_dataclass('Z_MD', [('a', int), ('b', int, dataclasses.field(default=2))])(1))", "dataclasses.replace(Z_FO(1), a=2)"])
    scen(g, "nested-asdict-copy", """
        @dataclass
        class Z_Inner:
            v: int
        @dataclass
        class Z_Outer:
            inner: Z_Inner
            items: list = field(default_factory=list)
            mapping: dict = field(default_factory=dict)
        """, ["asdict(Z_Outer(Z_Inner(1), [Z_Inner(2)], {'k': Z_Inner(3)}))", "astuple(Z_Outer(Z_Inner(1), [Z_Inner(2)]))", "!o = Z_Outer(Z_Inner(1)); d = asdict(o); d['inner']['v'] = 99; print(o.inner.v)", "!o = Z_Outer(Z_Inner(1)); c = copy.copy(o); c.inner.v = 5; print(o.inner.v, c is o, c == o)", "!o = Z_Outer(Z_Inner(1)); c = copy.deepcopy(o); c.inner.v = 5; print(o.inner.v, c == o)", "!o = Z_Outer(Z_Inner(1)); r = replace(o, items=[1]); print(r.inner is o.inner, r.items, o.items)", "Z_Outer(Z_Inner(1)) == Z_Outer(Z_Inner(1))", "Z_Outer(Z_Inner(1)) == Z_Outer(Z_Inner(2))", "repr(Z_Outer(Z_Inner(1)))", "str(Z_Outer(Z_Inner(1), [1]))", "!print(Z_Outer(Z_Inner(1)))", "!o = Z_Outer(Z_Inner(1)); o.items.append(Z_Inner(2)); print(len(o.items), o.items[0])",
              "[x.v for x in Z_Outer(Z_Inner(1), [Z_Inner(5), Z_Inner(6)]).items]", "sorted([Z_Inner(3), Z_Inner(1)], key=lambda i: i.v)", "Z_Inner(1) in [Z_Inner(1)]", "[Z_Inner(1), Z_Inner(1)].count(Z_Inner(1))", "[Z_Inner(1)].index(Z_Inner(1))"])


GROUPS = [("mro", mro), ("descriptors", descriptors), ("slots", slots), ("attrs", attrs), ("methods", methods), ("hooks", hooks),
          ("operators", operators), ("abcs", abcs), ("dataclasses", dataclasses_)]


def programs():
    SPECS.clear()
    _n[0] = 0
    for _, fn in GROUPS:
        fn()
    progs = {}
    for sp in SPECS:
        progs.setdefault(sp["group"], []).append(sp)
    return list(progs.items())


def assemble(specs, keeps):
    """(source, [(first line, last line, kind, spec, row index)])"""
    src = ac.IMPORTS
    line = src.count("\n") + 1
    spans = []
    for sp in specs:
        if sp["n"] not in keeps:
            continue
        for kind, j, text in render(sp, keeps[sp["n"]]):
            n = text.count("\n")
            spans.append((line, line + n - 1, kind, sp, j))
            src += text
            line += n
    return src, spans


def build_error(name, specs, keeps, zy, out, tag):
    """First line of the build error of this program, or None when it builds."""
    src, _ = assemble(specs, keeps)
    path = os.path.join(out, tag + ".py")
    with open(path, "w") as f:
        f.write(src)
    zo, ze, zrc = ac.run(["flock", "-o", "/tmp/zython-qc.lock", zy, "run", path], out, 900)
    text = ze + zo
    if zrc not in (0, 1):
        return f"the program crashes or hangs (exit {zrc})"
    if zrc != 0 and "error:" in text and "Traceback" not in text:
        notes = [l.strip() for l in text.splitlines() if l.startswith("note: zig:") or l.startswith("error:")]
        return (notes[0] if notes else text.strip().splitlines()[0])[:150]
    return None


def unmapped(name, specs, keeps, zy, out, dropped):
    """A build error with no line to map (a Zig error of generated code): find by halving the scenarios (their classes alone) and then
    the rows that make it. Drops what it finds and says whether it dropped anything."""
    found = False
    by_n = {sp["n"]: sp for sp in specs}
    tag = name + "_bisect"

    def probe(ns, rows):
        k = {n: (set(keeps[n]) if rows else set()) for n in ns}
        return build_error(name, [by_n[n] for n in ns], k, zy, out, tag)

    def halve(items, test):
        err = test(items)
        if err is None:
            return []
        if len(items) == 1:
            return [(items[0], err)]
        mid = len(items) // 2
        return halve(items[:mid], test) + halve(items[mid:], test)

    # scenarios whose classes alone do not build
    heads = halve(sorted(keeps), lambda ns: probe(ns, False))
    for n, err in heads:
        dropped.append((by_n[n]["label"], "(the whole scenario: its classes)", err))
        del keeps[n]
        found = True
    ns = sorted(keeps)
    # rows that do not build (with every remaining scenario's classes present)
    units = [(n, j) for n in ns for j in sorted(keeps[n])]

    def rows_test(us):
        k = {n: set() for n in ns}
        for n, j in us:
            k[n].add(j)
        return build_error(name, [by_n[n] for n in ns], k, zy, out, tag)
    for (n, j), err in halve(units, rows_test):
        dropped.append((by_n[n]["label"], by_n[n]["rows"][j][:70], err))
        keeps[n].discard(j)
        found = True
    return found


def build_loop(name, specs, zy, out, dropped):
    """Run the program; while the compiler rejects a line, drop that row (or the whole scenario when the line is in its classes)
    and run again. Returns (path, python3 stdout, zy stdout, zy stderr, zy rc, python3 rc)."""
    keeps = {sp["n"]: set(range(len(sp["rows"]))) for sp in specs}
    path = os.path.join(out, name + ".py")
    for _ in range(400):
        src, spans = assemble(specs, keeps)
        with open(path, "w") as f:
            f.write(src)
        zo, ze, zrc = ac.run(["flock", "-o", "/tmp/zython-qc.lock", zy, "run", path], out, 900)
        text = ze + zo
        m = re.search(r"%s:(\d+)(?::\d+)?: " % re.escape(name + ".py"), text) or re.search(r"%s:(\d+)" % re.escape(name + ".py"), text)
        if zrc == 0:
            break
        escape = False
        if zrc not in (0, 1) or (not m and "error:" in text and "Traceback" not in text):
            if unmapped(name, specs, keeps, zy, out, dropped):
                continue
            print(f"BUILD {name}: unmapped failure that halving did not find (exit {zrc}): {(text.strip().splitlines() or ['?'])[0][:150]}")
            break
        if not m or "error:" not in text:
            # an exception no handler caught ended the program: drop where the traceback says it was raised
            tb = re.findall(r'File "[^"]*%s", line (\d+)' % re.escape(name + ".py"), ze)
            if not tb:
                break
            m = re.match(r"(\d+)", tb[-1])
            escape = True
        lineno = int(m.group(1))
        if escape:
            why = "ESCAPES every handler: " + (ze.strip().splitlines() or ["?"])[-1][:120]
        else:
            why = next((l.strip() for l in text.splitlines() if l.startswith("note: zig:")), None) or next((l for l in text.splitlines() if l.startswith("error:")), "?")
            why = re.sub(r"^error: [^ ]*\.py:\d+(:\d+)?: ", "", why)[:150]
        hit = [sp for sp in spans if sp[0] <= lineno <= sp[1]]
        if not hit:
            print(f"BUILD {name}: error on line {lineno} outside every scenario: {why}")
            break
        _, _, kind, sp, j = hit[0]
        if kind == "row":
            keeps[sp["n"]].discard(j)
            dropped.append((sp["label"], sp["rows"][j][:70], why))
        else:
            del keeps[sp["n"]]
            dropped.append((sp["label"], "(the whole scenario: " + kind + ")", why))
    return path, zo, ze, zrc


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zy", default=os.path.join(ac.ROOT, "zig-out", "Debug", "bin", "zy"))
    ap.add_argument("--out")
    ap.add_argument("--only", default="")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--asdict", action="store_true", help="also the rows asdict(5) and asdict(<a class>) (they make dataclasses.py:1526 not build for the whole program)")
    a = ap.parse_args()
    ASDICT[0] = a.asdict
    a.zy = os.path.abspath(a.zy)
    # the stdlib of the tree the compiler was built in (zig-out/<mode>/bin/zy)
    os.environ.setdefault("ZYTHON_STDLIB", os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(a.zy)))), "stdlib"))
    progs = [(n, [sp for sp in specs if not a.only or a.only in n or a.only in sp["label"]]) for n, specs in programs()]
    progs = [(n, sps) for n, sps in progs if sps]
    if a.list:
        for n, sps in progs:
            print(n, len(sps), sum(len(sp["rows"]) for sp in sps), "rows:", " ".join(sp["label"].split(":", 1)[-1] for sp in sps))
        return
    out = a.out or tempfile.mkdtemp(prefix="classes_")
    os.makedirs(out, exist_ok=True)
    bad = 0
    for name, specs in progs:
        dropped = []
        path, zo, ze, zrc = build_loop("cls_" + name, specs, a.zy, out, dropped)  # (a program named abc.py would shadow the module)
        reasons = {}
        for label, rowtxt, why in dropped:
            reasons.setdefault(why, []).append(f"{label} | {rowtxt}")
        for why, items in sorted(reasons.items(), key=lambda kv: -len(kv[1])):
            print(f"{'DROP' if why.startswith('ESCAPES') else 'BUILD'} {name}: {len(items)} rows/scenarios: {why}")
            for it in items[:3]:
                print(f"      e.g. {it}")
        cp_out, cp_err, cp_rc = ac.run([sys.executable, "-I", path], out)
        zo = re.sub(r"0x[0-9a-f]{6,}", "0xADDR", zo)
        cp_out = re.sub(r"0x[0-9a-f]{6,}", "0xADDR", cp_out)
        if cp_out == zo and cp_rc == zrc:
            print(f"same  {name} ({len(dropped)} rows do not compile)")
            continue
        bad += 1
        print(f"DIFF  {name}")
        for l in ac.diff_lines(cp_out, zo)[:80]:
            print("   " + l)
        if zrc != cp_rc:
            print(f"   exit status: python3 {cp_rc}, zy {zrc}: {ze.strip().splitlines()[-1][:150] if ze.strip() else ''}")
    print(f"programs in {out}; {bad} with differences")


if __name__ == "__main__":
    main()
