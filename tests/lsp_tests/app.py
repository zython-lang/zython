from calc import add
class Point:
    def __init__(self, x, y):
        self.x = x
        self.y = y
    def norm(self):
        return (self.x ** 2 + self.y ** 2) ** 0.5
def scale(p: Point, k):
    "Scale a point."
    return Point(p.x * k, p.y * k)
origin = Point(0, 0)
pts = [scale(Point(1, 2), 3)]
print(pts[0].norm(), add(1, 2), origin.norm())
