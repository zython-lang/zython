import rapido

print(rapido.suma_floats([1.5, 2.25, 3]))
print(rapido.maximo(3, 9, 4), rapido.maximo("b", "a"))
print(rapido.intercambia((1, "dos")))
print(rapido.longitud_bytes(b"1011"))
p = rapido.Prog(2, 3, 5)
print(p, len(p), p[0], p[4], p.suma(), p.paso)
print(list(p))
total = 0
for x in p:
    total += x
print(total)
try:
    print(p[7])
except IndexError as e:
    print("IndexError:", e)
try:
    rapido.maximo()
except ValueError as e:
    print("ValueError:", e)
