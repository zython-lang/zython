# dataclass (frozen, order, field, __post_init__), namedtuple, Enum
from dataclasses import dataclass, field, replace, asdict
from collections import namedtuple
from enum import Enum, IntEnum, auto
@dataclass(order=True)
class P:
    x: int
    y: int = 0
    tags: list = field(default_factory=list, compare=False)
    area: int = field(init=False, default=0)
    def __post_init__(self):
        self.area = self.x * self.y
@dataclass(frozen=True)
class F:
    a: int
    b: str = "s"
print(P(1, 2), P(1, 2) < P(1, 3), P(2) == P(2), sorted([P(3), P(1)]))
f = F(1)
print(f, replace(f, a=9), asdict(f), hash(f) == hash(F(1)))
try:
    f.a = 2
except Exception as e:
    print(type(e).__name__)
Pt = namedtuple("Pt", ["x", "y"], defaults=[0])
p = Pt(1)
print(p, p.x, p[1], p._replace(y=5), p._asdict(), Pt._fields, tuple(p))
class Color(Enum):
    RED = 1
    GREEN = auto()
    def describe(self): return self.name.lower()
class N(IntEnum):
    A = 1
    B = 2
print(Color.RED, Color(2), Color["RED"], list(Color), Color.GREEN.value, Color.RED.describe())
print(N.B + 1, N.A < N.B, Color.RED is Color(1), Color.RED == 1, len(Color))

# An enumeration called through a name that holds it (`klass(value)`): the
# member, or ValueError.
def convert(value, klass):
    try:
        return klass(value)
    except ValueError:
        return value
print(repr(convert(2, Color)), repr(convert(9, Color)), convert(1, Color) is Color.RED)
