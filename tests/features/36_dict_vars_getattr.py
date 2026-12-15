# __dict__, vars(), setattr/getattr with computed names
class C:
    cls_attr = 1
    def __init__(self):
        self.a = 1
        self.b = "x"
c = C()
print(c.__dict__, vars(c), C.__dict__["cls_attr"])
c.__dict__["z"] = 5
print(c.z, sorted(vars(c)))
for name in ("p", "q"):
    setattr(c, name + "_v", name.upper())
print(c.p_v, getattr(c, "q_v"), getattr(c, "nope", "dflt"), hasattr(c, "a"))
delattr(c, "a")
print(sorted(c.__dict__))
fields = {"m": 1, "n": 2}
for k, v in fields.items():
    setattr(c, k, v)
print(sum(getattr(c, k) for k in fields))
try:
    getattr(c, "missing")
except AttributeError as e:
    print("AttributeError")
print(getattr(C, "cls_attr"), getattr(str, "upper")("a"), getattr("abc", "upper")())
class M:
    def go(self): return "go"
print(getattr(M(), "g" + "o")())
print(vars(c) is c.__dict__)
