# timeit: callables and code strings, repeat, autorange.
import timeit
print(timeit.timeit("1+1", number=10) >= 0)
def f():
    return sum(range(10))
t = timeit.Timer(f)
print(t.timeit(100) >= 0, len(t.repeat(3, 10)), len(timeit.repeat(f, repeat=2, number=5)))
n, tt = t.autorange()
print(n >= 1, tt >= 0.2)
print(callable(timeit.default_timer))
