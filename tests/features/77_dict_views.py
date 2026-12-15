# Views of a dict: d.keys(), d.values(), d.items() are live, set-like (keys, items), and typed dict_keys/dict_values/dict_items.
import collections.abc
d = {"a": 1, "b": 2}
k, v, it = d.keys(), d.values(), d.items()
print(k, v, it)
print(len(k), "a" in k, 1 in v, ("a", 1) in it)
d["c"] = 3
print(list(k), list(v), list(it))
print(k == {"a", "b", "c"}, k == ["a", "b", "c"], it == {("a", 1), ("b", 2), ("c", 3)})
print(sorted(k & {"a", "z"}), sorted(k | {"z"}), sorted(k - {"a"}), sorted(k ^ {"a", "z"}))
print(type(k).__name__, type(v).__name__, type(it).__name__)
print(list(reversed(k)), sorted(v), max(k), sum(v))
a, b, c = d.keys()
print(a, b, c, ", ".join(d.keys()))
print(k.isdisjoint({"x"}), {"a"} <= k, k >= {"a"})
for key, val in d.items():
    print(key, val, end=" ")
print()
del d["a"]
print(k, len(it))
print(repr(d.keys()), str(d.values()))
d = {"x": 3, "y": 1, "z": 2}
def ks(m):
    return m.keys()
def total(vs):
    s = 0
    for v in vs:
        s += v
    return s
kv = ks(d)
d["w"] = 0
print(list(kv), total(d.values()))
print([k.upper() for k in d.keys()], {k: v for k, v in d.items()})
print(list(zip(d.keys(), d.values())), list(enumerate(d.items())))
print(dict(d.items()) == d, sorted(set(d.keys())), tuple(d.values()), any(d.values()), all(d.values()))
print(sorted(d.items(), key=lambda kv: kv[1]), max(d.items(), key=lambda kv: kv[1]), min(d, key=d.get))
print(list(map(str, d.values())), list(reversed(d.items())))
print(next(iter(d.values())), f"{d.keys()}", str(d.items()))
print(d.keys() == d.keys(), d.values() == d.values(), d.items() == d.items(), bool(d.keys()), bool({}.keys()))
print(isinstance(kv, collections.abc.KeysView), isinstance(d.items(), collections.abc.ItemsView), isinstance(d.values(), collections.abc.ValuesView))
e = {}
if not e.values():
    print("empty")
views = [d.keys(), d.keys()]
print(views[0] == views[1], len(views[1]))
g = {1: "a", 2: "b"}
print(1 in g.keys(), "a" in g.values(), (2, "b") in g.items(), (2, "c") in g.items(), 3 in g.keys())
def anyv(x):
    return x
for name in sorted(anyv(d).keys()):
    print(name, end=" ")
print()
print(sorted(d.keys() - ["x"]), d.items() & {("x", 3)}, d.keys() | {"q"} == {"x", "y", "z", "w", "q"})
print(repr({}.keys()), repr({}.values()), repr({}.items()))
