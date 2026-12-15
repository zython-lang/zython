import functools
from functools import (lru_cache, cache, partial, reduce, wraps, cached_property,
                       total_ordering, cmp_to_key, singledispatch, partialmethod)


@lru_cache
def fib(n):
    return n if n < 2 else fib(n - 1) + fib(n - 2)


print(fib(30), fib.cache_info())
fib.cache_clear()
print(fib.cache_info(), fib.cache_parameters())


@lru_cache(maxsize=2)
def sq(x):
    print("compute", x)
    return x * x


print([sq(v) for v in [1, 2, 1, 3, 2, 1]], sq.cache_info(), sq.__wrapped__(7))


@lru_cache(maxsize=None, typed=True)
def ident(x):
    return repr(x)


print(ident(1), ident(1.0), ident(1), ident.cache_info())
cp = lru_cache(maxsize=8)(lambda a, b=2: a + b)
print(cp(1), cp(1, b=3), cp(1), cp.cache_info())


@cache
def fact(n):
    return 1 if n <= 1 else n * fact(n - 1)


print(fact(10), fact.cache_info())
p = partial(int, base=2)
print(p("101"), p.func is int, p.args, p.keywords)
add3 = partial(lambda a, b, c: a * 100 + b * 10 + c, 1, 2)
print(add3(3), reduce(lambda a, b: a * b, [1, 2, 3, 4]), reduce(lambda a, b: a + b, [], 10))
try:
    reduce(lambda a, b: a + b, [])
except TypeError as e:
    print("TypeError", e)


def deco(f):
    @wraps(f)
    def w(*a, **k):
        return f(*a, **k)
    return w


@deco
def documented(x):
    """The doc."""
    return x


print(documented(4), documented.__name__, documented.__doc__, documented.__wrapped__(5))


class Circle:
    def __init__(self, r):
        self.r = r
        self.calls = 0

    @cached_property
    def area(self):
        self.calls += 1
        return 3 * self.r * self.r


c = Circle(2)
print(c.area, c.area, c.calls)


@total_ordering
class V:
    def __init__(self, v):
        self.v = v

    def __eq__(self, o):
        return self.v == o.v

    def __lt__(self, o):
        return self.v < o.v


print(V(1) < V(2), V(2) >= V(1), V(1) > V(2), V(3) <= V(3))
print(sorted([3, 1, 2], key=cmp_to_key(lambda a, b: b - a)))


@singledispatch
def kind(x):
    return "object"


@kind.register
def _(x: int):
    return "int"


@kind.register(str)
def _(x):
    return "str"


print(kind(1), kind("a"), kind(1.5))


class Cell:
    def __init__(self):
        self.v = None

    def set(self, v):
        self.v = v

    set_one = partialmethod(set, 1)


ce = Cell()
ce.set_one()
print(ce.v)
