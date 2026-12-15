# math.random's own functions: the legacy generator (MT19937), the
# library's exact sequence for a seed.
import math
math.random.seed(42)
print(math.random.rand(3).tolist())
print(math.random.randn(2, 2).tolist())
print(math.random.randint(0, 10, size=5).tolist(), math.random.randint(1000000))
print(round(math.random.random(), 12), round(math.random.uniform(2.0, 5.0), 12), round(math.random.normal(1.0, 2.0), 12))
a = math.arange(10)
math.random.shuffle(a)
print(a.tolist(), math.random.permutation(6).tolist())
print(math.random.randint(0, 2**40, size=3).tolist())
math.random.seed(0)
print(round(math.random.standard_normal(), 12), math.random.randint(5, size=4).tolist())
try:
    math.random.seed(-1)
except ValueError as e:
    print("ValueError", e)
