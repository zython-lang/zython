"""2-D geometry: an immutable Vector with operators, an abstract Shape
hierarchy (circles, polygons, rectangles), cached properties, convex hulls,
segment intersections, point-in-polygon, triangulation by ear clipping, and
functools.singledispatch for rendering to an SVG-like text.
"""
import math
from abc import ABC, abstractmethod
from dataclasses import dataclass
from functools import cached_property, singledispatch, total_ordering


@total_ordering
@dataclass(frozen=True)
class Vec:
    x: float
    y: float

    def __add__(self, o):
        return Vec(self.x + o.x, self.y + o.y)

    def __sub__(self, o):
        return Vec(self.x - o.x, self.y - o.y)

    def __mul__(self, k):
        return Vec(self.x * k, self.y * k)

    __rmul__ = __mul__

    def __truediv__(self, k):
        return Vec(self.x / k, self.y / k)

    def __neg__(self):
        return Vec(-self.x, -self.y)

    def __abs__(self):
        return math.hypot(self.x, self.y)

    def __lt__(self, o):
        return (self.x, self.y) < (o.x, o.y)

    def dot(self, o):
        return self.x * o.x + self.y * o.y

    def cross(self, o):
        return self.x * o.y - self.y * o.x

    def rotate(self, angle):
        c, s = math.cos(angle), math.sin(angle)
        return Vec(self.x * c - self.y * s, self.x * s + self.y * c)

    def __format__(self, spec):
        spec = spec or ".2f"
        return f"({format(self.x, spec)}, {format(self.y, spec)})"


class Shape(ABC):
    @property
    @abstractmethod
    def area(self):
        ...

    @property
    @abstractmethod
    def perimeter(self):
        ...

    @abstractmethod
    def contains(self, p):
        ...

    def __lt__(self, other):
        return self.area < other.area

    def __repr__(self):
        return f"{type(self).__name__}(area={self.area:.3f})"


class Circle(Shape):
    __slots__ = ("center", "radius")

    def __init__(self, center, radius):
        if radius <= 0:
            raise ValueError("radius must be positive")
        self.center = center
        self.radius = radius

    @property
    def area(self):
        return math.pi * self.radius ** 2

    @property
    def perimeter(self):
        return math.tau * self.radius

    def contains(self, p):
        return abs(p - self.center) <= self.radius


class Polygon(Shape):
    def __init__(self, points):
        if len(points) < 3:
            raise ValueError("a polygon needs at least 3 points")
        self.points = list(points)

    @cached_property
    def signed_area(self):
        pts = self.points
        return sum(pts[i].cross(pts[(i + 1) % len(pts)]) for i in range(len(pts))) / 2

    @property
    def area(self):
        return abs(self.signed_area)

    @property
    def perimeter(self):
        pts = self.points
        return sum(abs(pts[(i + 1) % len(pts)] - pts[i]) for i in range(len(pts)))

    @cached_property
    def centroid(self):
        pts = self.points
        a = self.signed_area
        cx = cy = 0.0
        for i in range(len(pts)):
            p, q = pts[i], pts[(i + 1) % len(pts)]
            f = p.cross(q)
            cx += (p.x + q.x) * f
            cy += (p.y + q.y) * f
        return Vec(cx / (6 * a), cy / (6 * a))

    def contains(self, p):
        inside = False
        pts = self.points
        j = len(pts) - 1
        for i in range(len(pts)):
            a, b = pts[i], pts[j]
            if (a.y > p.y) != (b.y > p.y):
                x = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
                if p.x < x:
                    inside = not inside
            j = i
        return inside

    def is_convex(self):
        pts = self.points
        signs = set()
        for i in range(len(pts)):
            c = (pts[(i + 1) % len(pts)] - pts[i]).cross(pts[(i + 2) % len(pts)] - pts[(i + 1) % len(pts)])
            if c:
                signs.add(c > 0)
        return len(signs) == 1


class Rect(Polygon):
    def __init__(self, x, y, w, h):
        super().__init__([Vec(x, y), Vec(x + w, y), Vec(x + w, y + h), Vec(x, y + h)])
        self.w, self.h = w, h

    @property
    def area(self):
        return self.w * self.h


def convex_hull(points):
    pts = sorted(set(points))
    if len(pts) <= 2:
        return pts

    def half(seq):
        out = []
        for p in seq:
            while len(out) >= 2 and (out[-1] - out[-2]).cross(p - out[-1]) <= 0:
                out.pop()
            out.append(p)
        return out

    lower = half(pts)
    upper = half(reversed(pts))
    return lower[:-1] + upper[:-1]


def intersect(p1, p2, q1, q2):
    r, s = p2 - p1, q2 - q1
    denom = r.cross(s)
    if denom == 0:
        return None
    t = (q1 - p1).cross(s) / denom
    u = (q1 - p1).cross(r) / denom
    if 0 <= t <= 1 and 0 <= u <= 1:
        return p1 + r * t
    return None


def triangulate(poly):
    pts = list(poly.points)
    if poly.signed_area < 0:
        pts.reverse()
    tris = []
    guard = 0
    while len(pts) > 3 and guard < 1000:
        guard += 1
        for i in range(len(pts)):
            a, b, c = pts[i - 1], pts[i], pts[(i + 1) % len(pts)]
            if (b - a).cross(c - b) <= 0:
                continue
            tri = Polygon([a, b, c])
            if any(tri.contains(p) for p in pts if p not in (a, b, c)):
                continue
            tris.append((a, b, c))
            pts.pop(i)
            break
    tris.append(tuple(pts))
    return tris


@singledispatch
def render(shape):
    raise TypeError(f"cannot render {type(shape).__name__}")


@render.register
def _(shape: Circle):
    return f'<circle cx="{shape.center.x:g}" cy="{shape.center.y:g}" r="{shape.radius:g}"/>'


@render.register
def _(shape: Polygon):
    pts = " ".join(f"{p.x:g},{p.y:g}" for p in shape.points)
    return f'<polygon points="{pts}"/>'


@render.register
def _(shape: Rect):
    p = shape.points[0]
    return f'<rect x="{p.x:g}" y="{p.y:g}" width="{shape.w:g}" height="{shape.h:g}"/>'


def main():
    a, b = Vec(3, 4), Vec(1, -2)
    print(f"a={a} b={b:.1f} a+b={a + b} 2a={2 * a} |a|={abs(a)} a.b={a.dot(b)} axb={a.cross(b)}")
    print("rotated:", format(a.rotate(math.pi / 2), ".3f"), "hash equal:", hash(Vec(1, 2)) == hash(Vec(1.0, 2.0)))
    try:
        a.x = 5
    except AttributeError as e:
        print("frozen:", type(e).__name__)
    L = Polygon([Vec(0, 0), Vec(4, 0), Vec(4, 1), Vec(1, 1), Vec(1, 3), Vec(0, 3)])
    shapes = [Circle(Vec(0, 0), 1.5), L, Rect(2, 2, 3, 1.5), Polygon([Vec(0, 0), Vec(2, 0), Vec(1, 2)])]
    for s in sorted(shapes):
        print(f"{s!r:<28} perimeter {s.perimeter:7.3f}", render(s))
    print("L centroid:", format(L.centroid, ".4f"), "convex:", L.is_convex(), "rect convex:", shapes[2].is_convex())
    probes = [Vec(0.5, 0.5), Vec(2, 2), Vec(0.5, 2.5), Vec(3.9, 0.9)]
    print("in L:", [L.contains(p) for p in probes])
    tris = triangulate(L)
    print("triangles:", len(tris), "area sum:", sum(Polygon(list(t)).area for t in tris), "vs", L.area)
    pts = [Vec(math.cos(k) * (k % 5 + 1), math.sin(k * 1.3) * (k % 3 + 1)) for k in range(40)]
    hull = convex_hull(pts)
    print("hull:", len(hull), "points, area", round(Polygon(hull).area, 4), "all inside:",
          all(Polygon(hull).contains(p) or p in hull for p in pts if p not in hull))
    print("intersection:", intersect(Vec(0, 0), Vec(4, 4), Vec(0, 4), Vec(4, 0)), intersect(Vec(0, 0), Vec(1, 1), Vec(2, 0), Vec(3, 1)))
    for bad in (lambda: Circle(Vec(0, 0), 0), lambda: Polygon([Vec(0, 0), Vec(1, 1)]), lambda: render("square")):
        try:
            bad()
        except (ValueError, TypeError) as e:
            print("error:", e)


if __name__ == "__main__":
    main()
