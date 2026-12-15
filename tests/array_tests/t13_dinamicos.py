# Arrays de rango dinámico (la forma en una lista, el rango al ejecutar):
# cada operación sobre el dinámico da lo mismo que sobre el de rango fijo.
import math


def prueba(a, b, etiqueta: str) -> None:
    print("==", etiqueta)
    print(a)
    print(a.shape, a.ndim, a.size, a.dtype, len(a))
    print(a[1])
    print(a[1, 2], a[0][1])
    print(a[1:3])
    print(a.sum(), a.sum(axis=0), a.max(axis=1))
    print(a * 2 + b)
    print(a.T)
    print(a @ a.T)
    for fila in a:
        print(fila.sum())
    print((a > 5).sum(), a.astype(math.int64))
    print(a.reshape((2, 6)).shape)


dims = [3, 4]
d = math.arange(12.0).reshape(dims)
s = math.arange(12.0).reshape((3, 4))
v = math.arange(4.0)
prueba(s, v, "fijo")
prueba(d, v, "dinamico")
def prueba2(a, etiqueta: str) -> None:
    print("==", etiqueta)
    b = a.copy()
    b[1] = 7.0
    b[0, 1] = -1.0
    print(b)
    b[b > 6] = 0.0
    print(b)
    print(a.tolist())
    print(math.cumsum(a))
    print(math.concatenate([a, a]))
    print(math.sort(a * -1.0))
    print(a.mean(axis=0), a.argmax())
    print(math.sqrt(a) + 1.0)
    print(a.ravel(), a.flatten().shape)


s2 = math.arange(6.0).reshape((2, 3))
prueba2(s2, "fijo")
dims = []
n = 2
for i in range(n):
    dims.append(2 + i)
prueba2(math.arange(6.0).reshape(dims), "dinamico")
t = math.zeros([2, 2, 2])
t[1, 1, 1] = 5.0
print(t.sum(axis=2), t.ndim, t.shape)
