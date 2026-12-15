# A name bound first to an item of a dict that is still empty and then to an
# array (or an int): of that type, as is the dict, and `type()` of an array
# is its class.
import math

cache = {}


def f(k):
    if k in cache:
        res = cache[k]
    else:
        res = math.ones(3) * k
        cache[k] = res
    return res


memo = {}


def g(k):
    if k in memo:
        v = memo[k]
    else:
        v = k * 2 + 1
        memo[k] = v
    return v


a = f(2)
b = f(2)
print(a.sum(), b.sum(), (a + b).tolist(), type(a).__name__, type(a))
print(g(5), g(5), g(7) + g(5), sorted(memo.items()))
