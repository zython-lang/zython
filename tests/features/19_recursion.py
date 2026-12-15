# recursion
def fact(n):
    return 1 if n <= 1 else n * fact(n - 1)
def fib(n):
    return n if n < 2 else fib(n - 1) + fib(n - 2)
def ack(m, n):
    if m == 0:
        return n + 1
    if n == 0:
        return ack(m - 1, 1)
    return ack(m - 1, ack(m, n - 1))
def even(n): return True if n == 0 else odd(n - 1)
def odd(n): return False if n == 0 else even(n - 1)
def hanoi(n, a, b, c):
    return 0 if n == 0 else hanoi(n - 1, a, c, b) + 1 + hanoi(n - 1, c, b, a)
def flat(x):
    return [y for e in x for y in flat(e)] if isinstance(e := x, list) else [x]
print(fact(20), fact(25), fib(20), ack(2, 3))
print(even(100), odd(7), hanoi(10, "a", "b", "c"))
print(flat([1, [2, [3, [4]]], 5]))
def depth(n):
    return 0 if n == 0 else 1 + depth(n - 1)
print(depth(900))
def inf(n): return inf(n + 1)
try:
    inf(0)
except RecursionError:
    print("RecursionError")
