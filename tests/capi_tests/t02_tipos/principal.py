import vectores

a = vectores.Vector(3.0, 4.0)
b = vectores.Vector(y=1.0)
print(a, b)
print(a.x, a.y, a.norma())
c = a.escala(2)
print(c, round(a.angulo, 6))
a.x = 6.0
print(a, a.norma())
print(a == vectores.Vector(6.0, 4.0), a == b)
print(vectores.suma_normas([vectores.Vector(3, 4), vectores.Vector(0, 2)]))
try:
    vectores.suma_normas([1, 2])
except TypeError as e:
    print("TypeError:", e)
try:
    a.escala("no")
except TypeError as e:
    print("TypeError")
s = a + vectores.Vector(1, 1)
print(s, s.norma() > 8)
