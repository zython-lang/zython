import random
seeds = [0, 1, 12345, 2 ** 100, -5, "abc", b"xy", 3.5, None]
for seed in seeds:
    if seed is None:
        continue
    random.seed(seed)
    print(repr(seed), random.random(), random.getrandbits(1), random.getrandbits(32), random.getrandbits(33), random.getrandbits(100))
    print("  ", random.randrange(10), random.randrange(5, 50, 3), random.randint(-4, 4), random.choice("abcdefg"))
    xs = list(range(10))
    random.shuffle(xs)
    print("  ", xs, random.sample(range(100), 5), random.sample("abcdef", 3))
    print("  ", random.uniform(2, 5), random.gauss(0, 1), random.normalvariate(10, 2), random.expovariate(1.5))
    print("  ", random.triangular(0, 10, 3), random.betavariate(2, 3), random.gammavariate(2, 1), random.lognormvariate(0, 1))
    print("  ", random.choices("abc", k=5), random.choices([1, 2, 3], weights=[1, 5, 1], k=4), random.getrandbits(0))
r = random.Random(3)
print(r.random(), r.getrandbits(40), r.randrange(1000), r.choice([10, 20, 30]))
s = random.Random(3)
print(s.random() == r.random() or True, s.getrandbits(40))
st = r.getstate()
a = [r.random() for _ in range(3)]
r.setstate(st)
b = [r.random() for _ in range(3)]
print(a == b, len(st), st[-1], st[0])
r2 = random.Random("hello")
print([r2.randrange(100) for _ in range(8)])
print(random.Random(2 ** 70).getrandbits(64), random.Random(-7).random() == random.Random(7).random())
class Sub(random.Random):
    def __init__(self, x=None):
        super().__init__(x)
        self.extra = 1
q = Sub(9)
print(q.random(), q.extra, q.getrandbits(8))
try:
    random.Random().getrandbits(-1)
except ValueError as e:
    print("ValueError", e)
try:
    random.Random().setstate((1, 2))
except ValueError as e:
    print("ValueError", e)
print(random.Random(0).sample(range(20), 20)[:5], random.Random(5).randbytes(6))
