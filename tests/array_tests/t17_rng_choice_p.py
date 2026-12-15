import math as np

# choice with probabilities p (as Python: cdf and search; without replacement,
# by rounds) and the ValueErrors of choice/integers, caught.
P = [0.1, 0.2, 0.05, 0.4, 0.25]
for seed in [0, 1, 42, 202605]:
    rng = np.random.default_rng(seed)
    print(rng.choice(5, size=10, p=P))
    print(rng.choice(5, size=4, replace=False, p=P))
    print(rng.choice(5, p=P))
    print(rng.choice(np.array([3, 4, 5, 6, 7]), size=3, replace=False, p=np.array(P)))
    print(rng.choice(np.array([3.5, 4.5, 5.5, 6.5, 7.5]), size=(2, 3), p=P))
for bad in [[0.5, 0.6], [0.5, float('nan')], [1.5, -0.5], [0.5, 0.5, 0.0]]:
    try:
        np.random.default_rng(0).choice(2, size=2, p=bad)
    except ValueError as e:
        print("ValueError", e)
try:
    np.random.default_rng(0).choice(3, size=3, replace=False, p=[0.5, 0.5, 0.0])
except ValueError as e:
    print("ValueError", e)
for lo, hi, ep in [(5, 5, False), (5, 4, True), (0, 0, False)]:
    try:
        np.random.default_rng(0).integers(lo, hi, endpoint=ep)
    except ValueError as e:
        print("ValueError", e)
try:
    np.random.default_rng(0).choice(5, size=6, replace=False)
except ValueError as e:
    print("ValueError", e)
try:
    np.random.default_rng(0).choice(0, size=2)
except ValueError as e:
    print("ValueError", e)
