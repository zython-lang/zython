import _random
for seed in (0, 1, 12345, 2 ** 100, -5, 2 ** 32, 2 ** 64 - 1):
    r = _random.Random(seed)
    print(seed, r.random(), r.getrandbits(1), r.getrandbits(32), r.getrandbits(33), r.getrandbits(100), r.getrandbits(0))
r = _random.Random(3)
st = r.getstate()
a = [r.random() for _ in range(700)]
r.setstate(st)
b = [r.random() for _ in range(700)]
print(a == b, len(st), st[-1], st[0], sum(a) > 300)
q = _random.Random()
q.seed(99)
p = _random.Random(99)
print(q.random() == p.random(), p.getstate()[-1])
class Sub(_random.Random):
    def __init__(self, x=None):
        self.seed(x)
        self.extra = 5
s = Sub(7)
print(s.random(), s.extra)
for bad in (lambda: r.getrandbits(-1), lambda: r.setstate((1, 2)), lambda: r.getrandbits("x")):
    try:
        bad()
    except (ValueError, TypeError) as e:
        print(type(e).__name__, e)
