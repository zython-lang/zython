import pprint
data = {"name": "x" * 30, "items": list(range(30)), "nested": {"a": [1, 2, {"k": (1, 2, 3)}], "b": None},
        "long": ["word%d" % i for i in range(12)]}
pprint.pprint(data)
pprint.pprint(data, width=40, indent=2)
pprint.pprint(data, depth=2)
pprint.pprint(list(range(40)), compact=True, width=50)
print(pprint.pformat({"b": 1, "a": 2}, sort_dicts=False))
print(pprint.pformat({"b": 1, "a": 2}))
print(pprint.isreadable([1, "a"]), pprint.isrecursive([1]))
l = [1, 2]
l.append(l)
print(pprint.pformat(l).replace(str(id(l)), "ID"), pprint.isrecursive(l), pprint.isreadable(l))
pp = pprint.PrettyPrinter(width=30, underscore_numbers=True)
print(pp.pformat([1000000, 2, "three" * 5, {"a" * 10: "b" * 10}]))
print(pprint.saferepr({"a": (1, 2)}))
print(pprint.pformat("a long string " * 8, width=30))
print(pprint.pformat(b"bytes " * 10, width=30))
print(pprint.pformat(set(range(15)), width=30), pprint.pformat(frozenset([3])))
from collections import OrderedDict, defaultdict, Counter, deque
print(pprint.pformat(OrderedDict(a=1, b=2), width=10))
print(pprint.pformat(Counter("abracadabra"), width=20))
print(pprint.pformat(deque(range(20), maxlen=30), width=30))
from types import SimpleNamespace
print(pprint.pformat(SimpleNamespace(a=1, b=[1, 2]), width=20))
