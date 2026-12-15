import math


class Point:
    def __init__(self, i):
        self.x = math.sin(i)
        self.y = math.cos(i) * 3
        self.z = (self.x * self.x) / 2

    def normalize(self):
        norm = math.sqrt(self.x * self.x + self.y * self.y + self.z * self.z)
        self.x /= norm
        self.y /= norm
        self.z /= norm

    def maximize(self, other):
        self.x = self.x if self.x > other.x else other.x
        self.y = self.y if self.y > other.y else other.y
        self.z = self.z if self.z > other.z else other.z
        return self


def main():
    n = 200_000
    total = 0.0
    for _ in range(10):
        points = [Point(i) for i in range(n)]
        for p in points:
            p.normalize()
        nxt = points[0]
        for p in points[1:]:
            nxt = nxt.maximize(p)
        total += nxt.x + nxt.y + nxt.z
    print(f"{total:.6f}")


main()
