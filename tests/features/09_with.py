# with statement: several managers, as targets
class CM:
    def __init__(self, name, swallow=False):
        self.name, self.swallow = name, swallow
    def __enter__(self):
        print("enter", self.name)
        return self.name.upper()
    def __exit__(self, et, ev, tb):
        print("exit", self.name, et.__name__ if et else None)
        return self.swallow

with CM("a") as x, CM("b") as y:
    print(x, y)
with CM("c", swallow=True):
    raise ValueError("hidden")
print("after")
try:
    with CM("d"):
        raise KeyError("k")
except KeyError:
    print("propagated")
with (CM("e") as p, CM("f") as q):
    print(p + q)
with CM("g") as (a, *_):
    print(a)

# A manager that may be None (a value of no fixed type).
def pick(i):
    return [CM("h"), None, 3][i]
m = pick(0)
with m as v:
    print("in", v is not None)
