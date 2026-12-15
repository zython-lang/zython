# decorators, functools.wraps, lru_cache, cache, partial
import functools
def logged(f):
    @functools.wraps(f)
    def w(*a, **k):
        print("call", f.__name__, a, k)
        return f(*a, **k)
    return w
@logged
def add(a, b=1):
    "adds"
    return a + b
print(add(1, b=2), add.__name__, add.__doc__)
def rep(n):
    def deco(f):
        def w(*a):
            return [f(*a) for _ in range(n)]
        return w
    return deco
@rep(2)
def one(x):
    return x
print(one(5))
calls = 0
@functools.lru_cache(maxsize=None)
def fib(n):
    global calls
    calls += 1
    return n if n < 2 else fib(n - 1) + fib(n - 2)
print(fib(30), calls)
@functools.cache
def sq(n):
    return n * n
print(sq(4), sq(4))
p = functools.partial(int, base=2)
print(p("101"), functools.partial(pow, 2)(5))
# a class as decorator, decorated methods, cache_info
class Counted:
    def __init__(self, f):
        self.f, self.n = f, 0
    def __call__(self, *a):
        self.n += 1
        return self.f(*a)
@Counted
def triple(x):
    return 3 * x
print(triple(2), triple(3), triple.n)
def twice(f):
    @functools.wraps(f)
    def w(self, *a):
        return f(self, *a) * 2
    return w
class K:
    @twice
    def m(self, v):
        return v + 1
print(K().m(1), K.m.__name__)
print(fib.cache_info())
@functools.lru_cache(maxsize=2)
def small(n):
    return n
small(1); small(2); small(1); small(3); small(2)
print(small.cache_info())
# stacked decorators that return a lambda
def bold(f):
    return lambda *a: "<b>" + f(*a) + "</b>"
def ital(f):
    return lambda *a: "<i>" + f(*a) + "</i>"
@bold
@ital
def hello(n):
    return "hi " + n
print(hello("x"))
