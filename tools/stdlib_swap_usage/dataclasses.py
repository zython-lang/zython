import dataclasses
from dataclasses import dataclass, field, asdict, astuple, replace, fields, is_dataclass, FrozenInstanceError

@dataclass
class P:
    x: int
    y: int = 0
    tags: list = field(default_factory=list)

@dataclass(frozen=True, order=True)
class F:
    a: int
    b: str = "z"

p = P(1)
p.tags.append("t")
print(p, p == P(1, 0, ["t"]), asdict(p), astuple(p))
print(replace(p, y=5), [f.name for f in fields(P)], is_dataclass(P), is_dataclass(3))
f = F(2, "q")
print(f, F(1) < F(2), sorted([F(3), F(1)]), hash(F(1)) == hash(F(1)))
try:
    f.a = 9
except FrozenInstanceError:
    print("FrozenInstanceError")

@dataclass
class Q(P):
    z: int = 7
    def __post_init__(self):
        self.z += 1
print(Q(1, 2), dataclasses.MISSING is not None)
