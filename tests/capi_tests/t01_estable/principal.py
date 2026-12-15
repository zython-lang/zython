import zyprueba

print(zyprueba.suma(2, 40))
print(zyprueba.saluda("mundo"))
print(zyprueba.media([1.0, 2.5, 4.0]))
print(zyprueba.divmod_(17, 5))
d = zyprueba.cuenta("a b a c b a")
print(sorted(d.items()))
print(zyprueba.nada())
print(zyprueba.opciones("ab"), zyprueba.opciones("x", veces=3, sep="+"))
print(zyprueba.VERSION, zyprueba.NOMBRE)
try:
    zyprueba.media([])
except ValueError as e:
    print("ValueError:", e)
try:
    zyprueba.divmod_(1, 0)
except ZeroDivisionError as e:
    print("ZeroDivisionError:", e)
try:
    zyprueba.media("no")
except TypeError as e:
    print("TypeError:", e)
total = 0
for i in range(100000):
    total += zyprueba.suma(i, 1)
print(total)
