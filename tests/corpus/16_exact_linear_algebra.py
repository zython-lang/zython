"""Exact linear algebra with fractions.Fraction: a Matrix class with
operator overloading, Gaussian elimination (rank, determinant, inverse,
solving systems), least squares, a Markov chain's steady state, and a
polynomial class with arithmetic, evaluation and interpolation.
"""
from fractions import Fraction
from itertools import product


class Matrix:
    def __init__(self, rows):
        self.rows = [[Fraction(x) for x in row] for row in rows]
        self.n = len(self.rows)
        self.m = len(self.rows[0]) if self.rows else 0

    @classmethod
    def identity(cls, n):
        return cls([[1 if i == j else 0 for j in range(n)] for i in range(n)])

    def __getitem__(self, ij):
        i, j = ij
        return self.rows[i][j]

    def __eq__(self, other):
        return isinstance(other, Matrix) and self.rows == other.rows

    def __add__(self, other):
        return Matrix([[a + b for a, b in zip(r1, r2)] for r1, r2 in zip(self.rows, other.rows)])

    def __sub__(self, other):
        return self + other * -1

    def __mul__(self, other):
        if isinstance(other, Matrix):
            if self.m != other.n:
                raise ValueError(f"cannot multiply {self.n}x{self.m} by {other.n}x{other.m}")
            cols = list(zip(*other.rows))
            return Matrix([[sum(a * b for a, b in zip(row, col)) for col in cols] for row in self.rows])
        return Matrix([[x * other for x in row] for row in self.rows])

    __rmul__ = __mul__

    def __pow__(self, k):
        result = Matrix.identity(self.n)
        base = self
        while k:
            if k & 1:
                result = result * base
            base = base * base
            k >>= 1
        return result

    def T(self):
        return Matrix([list(col) for col in zip(*self.rows)])

    def echelon(self):
        rows = [r[:] for r in self.rows]
        pivots = []
        swaps = 0
        r = 0
        for c in range(self.m):
            pivot = next((i for i in range(r, self.n) if rows[i][c] != 0), None)
            if pivot is None:
                continue
            if pivot != r:
                rows[r], rows[pivot] = rows[pivot], rows[r]
                swaps += 1
            for i in range(self.n):
                if i != r and rows[i][c] != 0:
                    f = rows[i][c] / rows[r][c]
                    rows[i] = [a - f * b for a, b in zip(rows[i], rows[r])]
            pivots.append((r, c))
            r += 1
            if r == self.n:
                break
        return rows, pivots, swaps

    def rank(self):
        return len(self.echelon()[1])

    def det(self):
        if self.n != self.m:
            raise ValueError("determinant of a non-square matrix")
        rows, pivots, swaps = self.echelon()
        if len(pivots) < self.n:
            return Fraction(0)
        d = Fraction(-1) ** swaps
        for i in range(self.n):
            d *= rows[i][i]
        return d

    def inverse(self):
        aug = Matrix([row + idrow for row, idrow in zip(self.rows, Matrix.identity(self.n).rows)])
        rows, pivots, _ = aug.echelon()
        if len(pivots) < self.n or any(c >= self.n for _, c in pivots):
            raise ZeroDivisionError("matrix is singular")
        return Matrix([[x / rows[i][i] for x in rows[i][self.n:]] for i in range(self.n)])

    def solve(self, b):
        return self.inverse() * Matrix([[x] for x in b])

    def __str__(self):
        cells = [[str(x) for x in row] for row in self.rows]
        w = max((len(c) for row in cells for c in row), default=1)
        return "\n".join("[" + " ".join(c.rjust(w) for c in row) + "]" for row in cells)


class Poly:
    def __init__(self, coeffs):
        coeffs = [Fraction(c) for c in coeffs]
        while len(coeffs) > 1 and coeffs[-1] == 0:
            coeffs.pop()
        self.c = coeffs

    def __call__(self, x):
        acc = Fraction(0)
        for c in reversed(self.c):
            acc = acc * x + c
        return acc

    def __add__(self, o):
        n = max(len(self.c), len(o.c))
        return Poly([(self.c[i] if i < len(self.c) else 0) + (o.c[i] if i < len(o.c) else 0) for i in range(n)])

    def __mul__(self, o):
        if not isinstance(o, Poly):
            return Poly([c * o for c in self.c])
        out = [Fraction(0)] * (len(self.c) + len(o.c) - 1)
        for (i, a), (j, b) in product(enumerate(self.c), enumerate(o.c)):
            out[i + j] += a * b
        return Poly(out)

    def derivative(self):
        return Poly([i * c for i, c in enumerate(self.c)][1:] or [0])

    def __repr__(self):
        terms = []
        for i, c in reversed(list(enumerate(self.c))):
            if c == 0 and len(self.c) > 1:
                continue
            x = "" if i == 0 else ("x" if i == 1 else f"x^{i}")
            coef = str(c) if (c != 1 or i == 0) else ""
            terms.append(f"{coef}{x}" if coef and x else coef or x)
        return " + ".join(terms).replace("+ -", "- ")


def lagrange(points):
    total = Poly([0])
    for i, (xi, yi) in enumerate(points):
        term = Poly([yi])
        for j, (xj, _) in enumerate(points):
            if i != j:
                term = term * Poly([-Fraction(xj), 1]) * Fraction(1, xi - xj)
        total = total + term
    return total


def main():
    A = Matrix([[2, 1, -1], [-3, -1, 2], [-2, 1, 2]])
    print("A =\n" + str(A))
    print("det(A) =", A.det(), "rank", A.rank())
    print("x =", [str(r[0]) for r in A.solve([8, -11, -3]).rows])
    inv = A.inverse()
    print("A^-1 =\n" + str(inv))
    print("A * A^-1 == I:", A * inv == Matrix.identity(3))
    S = Matrix([[1, 2, 3], [4, 5, 6], [7, 8, 9]])
    print("singular rank", S.rank(), "det", S.det())
    try:
        S.inverse()
    except ZeroDivisionError as e:
        print("inverse:", e)
    try:
        A * Matrix([[1, 2]])
    except ValueError as e:
        print("error:", e)
    # Least squares fit of y = a + b x through noisy points.
    xs = [0, 1, 2, 3, 4, 5]
    ys = [1, Fraction(5, 2), 4, Fraction(11, 2), 8, 9]
    X = Matrix([[1, x] for x in xs])
    Y = Matrix([[y] for y in ys])
    beta = (X.T() * X).inverse() * (X.T() * Y)
    print("least squares: a =", beta[0, 0], "b =", beta[1, 0])
    P = Matrix([[Fraction(9, 10), Fraction(1, 10), 0], [Fraction(1, 2), 0, Fraction(1, 2)], [0, Fraction(1, 4), Fraction(3, 4)]])
    M = (P.T() - Matrix.identity(3)).rows[:2] + [[1, 1, 1]]
    steady = Matrix(M).solve([0, 0, 1])
    print("steady state:", [str(r[0]) for r in steady.rows], "after 64 steps:", [f"{float(x):.6f}" for x in (P ** 64).rows[0]])
    fib = Matrix([[1, 1], [1, 0]]) ** 90
    print("fib(90) =", fib[0, 1])
    p = Poly([1, -3, 0, 2])
    q = Poly([0, 1, 1])
    print("p =", p, "| q =", q)
    print("p*q =", p * q, "| p' =", p.derivative(), "| p(3/2) =", p(Fraction(3, 2)))
    pts = [(0, 1), (1, 3), (2, 11), (3, 31)]
    L = lagrange(pts)
    print("interpolant:", L, "check:", [L(x) == y for x, y in pts], "L(10) =", L(10))


if __name__ == "__main__":
    main()
