import math as np

# The same numbers as Python's array library for the same seed (PCG64 seeded
# by SeedSequence): random, integers, choice, permutation, shuffle, uniform;
# normal by its statistics.
for seed in [0, 1, 42, 202605, 2**40 + 7]:
    rng = np.random.default_rng(seed)
    x = rng.random(4)
    print([float(v) for v in x])
    print(rng.random())
    print(rng.integers(0, 10, size=8))
    print(rng.integers(-5, 2**40, size=3))
    print(rng.integers(7), rng.integers(3, 9), rng.integers(0, 10, endpoint=True))
    print(rng.integers(0, 5, size=6, endpoint=True))
    print(rng.choice(52, size=5, replace=False))
    print(rng.choice(20000, size=500, replace=False)[:6])
    print(rng.choice(10, size=6))
    print(rng.choice(np.array([10, 20, 30, 40, 50]), size=3, replace=False))
    print(rng.choice(np.array([10, 20, 30, 40, 50]), size=3, replace=False, shuffle=False))
    print(rng.choice(np.array([7, 8, 9]), size=4), rng.choice(7))
    print(rng.permutation(10))
    a = np.arange(12)
    rng.shuffle(a)
    print(a)
    u = rng.uniform(-1.0, 3.0, size=3)
    print([float(v) for v in u])
rng = np.random.default_rng(202605)
boards = np.zeros((256, 5), dtype=np.int32)
for i in range(256):
    boards[i] = rng.choice(52, size=5, replace=False)
print(boards.shape, int(boards.sum()), boards[0], boards[255])
n = np.random.default_rng(3).normal(2.0, 3.0, size=200000)
print(bool(1.97 < n.mean() < 2.03), bool(2.97 < n.std() < 3.03))
s = np.random.default_rng(4).standard_normal(400000)
print(bool(abs(s.mean()) < 0.01), bool(0.99 < s.std() < 1.01), bool(0.0005 < float((s > 3.0).mean()) < 0.0021), bool(0.0001 < float((s < -3.5).mean()) < 0.0004))
