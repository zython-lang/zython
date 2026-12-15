# structural pattern matching
class Point:
    __match_args__ = ("x", "y")
    def __init__(self, x, y):
        self.x, self.y = x, y

def f(v):
    match v:
        case 0 | 1:
            return "small"
        case int(n) if n > 100:
            return f"big {n}"
        case [a, b]:
            return f"pair {a},{b}"
        case [a, *rest]:
            return f"seq {a} {rest}"
        case {"k": val, **rest}:
            return f"map {val} {rest}"
        case Point(x=0, y=yy):
            return f"on y axis {yy}"
        case Point(a, b):
            return f"point {a} {b}"
        case "hi" | "hello":
            return "greeting"
        case str() as s:
            return "str " + s
        case None:
            return "none"
        case _:
            return "other"

for v in [0, 1, 500, 7, [1, 2], [1, 2, 3], {"k": 1, "z": 2}, Point(0, 5),
          Point(1, 2), "hi", "yo", None, 3.5]:
    print(f(v))
