# math.grad / math.value_and_grad (autograd en modo inverso) sobre funciones
# escritas con floats normales: aritmética, math.*, bucles, ramas, varios
# argumentos, acumuladores que empiezan en 0.0. Los valores esperados
# coinciden con las derivadas exactas y con diferencias finitas.
import math


def f(x):
    return x * math.sin(x) + math.exp(x) / x


def g(x, y):
    return x * x * y + 3.0 * x - y / x


df = math.grad(f)
print(round(df(1.5), 10))
print(round(math.grad(g)(2.0, 5.0), 10))
v, d = math.value_and_grad(f)(0.7)
print(round(v, 10), round(d, 10))
# Derivadas exactas, para comparar:
x = 1.5
print(round(math.sin(x) + x * math.cos(x) + (math.exp(x) * x - math.exp(x)) / (x * x), 10))
print(round(2 * 2.0 * 5.0 + 3.0 + 5.0 / 4.0, 10))
def p(x, n: int):
    s = 0.0
    for k in range(1, n + 1):
        s += x ** k / k
    return s


def q(x):
    if x > 1.0:
        return math.sqrt(x) * math.log(x)
    return math.tanh(x) * math.cos(x) - x


dp = math.grad(p)
dq = math.grad(q)
print(round(dp(0.9, 6), 6))
print(round(dq(2.5), 6))
print(round(dq(0.4), 6))

# Tensores: el gradiente de una pérdida respecto a una matriz de pesos,
# comprobado con diferencias finitas, y unos pasos de descenso.
def perdida(W, X, Y):
    P = math.tanh(X @ W)
    return ((P - Y) ** 2).mean()

X = math.array([[0.1, 0.5, -0.3], [0.8, -0.2, 0.4], [0.3, 0.9, 0.7], [-0.6, 0.1, 0.2]])
Y = math.array([[0.2, -0.1], [0.5, 0.3], [-0.4, 0.6], [0.1, 0.0]])
W = math.array([[0.3, -0.2], [0.1, 0.4], [-0.5, 0.2]])
g = math.grad(perdida)(W, X, Y)
print(g.shape)
h = 1e-6
peor = 0.0
for i in range(3):
    for j in range(2):
        Wp = W.copy()
        Wp[i, j] += h
        Wm = W.copy()
        Wm[i, j] -= h
        fd = (perdida(Wp, X, Y) - perdida(Wm, X, Y)) / (2 * h)
        peor = max(peor, abs(fd - g[i, j]))
print(peor < 1e-7)
antes = perdida(W, X, Y)
for paso in range(100):
    W = W - 0.5 * math.grad(perdida)(W, X, Y)
print(perdida(W, X, Y) < antes * 0.5)
