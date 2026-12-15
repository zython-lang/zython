import timeit
from timeit import Timer, timeit as ti, repeat, default_timer

t = Timer("sum(range(100))")
r = t.timeit(number=50)
print(r >= 0, len(repeat("pass", number=3, repeat=2)) == 2, ti(lambda: None, number=5) >= 0)
cnt = [0]
def f():
    cnt[0] += 1
Timer(f).timeit(number=7)
print(cnt[0], default_timer() > 0)
t2 = Timer("x += 1", setup="x = 0")
print(t2.timeit(number=4) >= 0, len(t2.autorange()) == 2)
try:
    Timer("1 +").timeit()
except SyntaxError:
    print("SyntaxError")
