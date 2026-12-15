# collections that mix types
m = [1, "a", None, 2.5, True, (1, 2), [3], {"k": 1}, b"b", 1j]
print(m)
print([type(x).__name__ for x in m])
d = {1: "int", "a": "str", None: "none", (1, 2): "tuple", 2.5: "float"}
print(d, d[None], d[(1, 2)])
s = {1, "a", None, (1, 2)}
print(len(s), "a" in s, None in s)
m.append("end")
m[0] = "first"
print(m[0], m[-1], len(m))
print([x for x in m if isinstance(x, (int, float)) and not isinstance(x, bool)])
t = (1, "a", None)
print(t, [x is None for x in t])
print(1 == 1.0 == True, [1, "a"] == [1, "a"], [1, "a"] != [1, "b"])
try:
    sorted([1, "a"])
except TypeError:
    print("TypeError")
print(sorted([3, 1.5, True, 2]), max(1, 2.5), sum([1, 2.5, True]))
