import enum
from enum import Enum, IntEnum, Flag, IntFlag, StrEnum, auto, unique

class Color(Enum):
    RED = 1
    GREEN = 2
    BLUE = 3
    def describe(self):
        return self.name.lower() + "=" + str(self.value)

print(Color.RED, repr(Color.GREEN), Color(3), Color["RED"], Color.BLUE.describe())
print([c.name for c in Color], len(Color), Color.RED in Color, Color.RED is Color(1))
print(Color.RED == Color.RED, Color.RED == 1, hash(Color.RED) == hash(Color.RED))

class Num(IntEnum):
    ONE = 1
    TWO = 2
print(Num.ONE + 1, Num.TWO > Num.ONE, int(Num.TWO), sorted([Num.TWO, Num.ONE]))

class Perm(Flag):
    R = auto()
    W = auto()
    X = auto()
rw = Perm.R | Perm.W
print(rw, Perm.R in rw, Perm.X in rw, rw & Perm.W, ~rw, rw.value, bool(Perm(0)))

class Mode(IntFlag):
    A = 1
    B = 2
print(Mode.A | Mode.B, int(Mode.A | Mode.B) + 4, Mode(3))

class Name(StrEnum):
    X = auto()
    Y = "why"
print(Name.X, Name.Y, Name.X.upper(), Name("why") is Name.Y)

@unique
class U(Enum):
    A = 1
    B = 2
print(U.A.name, U.B.value)
try:
    Color(9)
except ValueError as e:
    print("ValueError", e)

fb = enum.FlagBoundary
print([m.name for m in fb], enum.STRICT is fb.STRICT)
