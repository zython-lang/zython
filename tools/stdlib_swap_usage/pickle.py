import io
import pickle
from pickle import dumps, loads, dump, load, Pickler, Unpickler, HIGHEST_PROTOCOL, PicklingError

obj = {"a": [1, 2.5, "s", None, True], "t": (1, 2), "b": b"by", "s": {1, 2}, "n": 10 ** 20}
for proto in (0, 2, 4):
    print(proto, loads(dumps(obj, protocol=proto)) == obj)
print(HIGHEST_PROTOCOL, dumps([1, 2], protocol=2))
buf = io.BytesIO()
dump([1, "x"], buf)
buf.seek(0)
print(load(buf))
class C:
    def __init__(self, v):
        self.v = v
c = loads(dumps(C(5)))
print(c.v, type(c).__name__)
class R:
    def __reduce__(self):
        return (list, ((1, 2),))
print(loads(dumps(R())))
try:
    loads(b"garbage")
except pickle.UnpicklingError:
    print("UnpicklingError")
try:
    dumps(lambda: 1)
except (PicklingError, AttributeError) as e:
    print("unpicklable")
