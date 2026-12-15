# _csv real de CPython: el lector, y el escritor con un objeto de Zython como
# archivo (C llama a su método write).
import _csv

filas = ["a,b,c", "1,\"dos, tres\",4", "x,,z"]
for fila in _csv.reader(filas):
    print(fila, len(fila))

class Salida:
    def __init__(self):
        self.partes = []
    def write(self, s):
        self.partes.append(s)
        return len(s)

out = Salida()
w = _csv.writer(out)
w.writerow(["uno", "dos, tres", 3])
w.writerow([1.5, None, "q\"x"])
print(repr("".join(out.partes)))
print(_csv.QUOTE_MINIMAL, _csv.QUOTE_ALL)

# Texto no ASCII: 1, 2 y 4 bytes por carácter en la forma de CPython.
for fila in _csv.reader(["ñandú,€uro,🐍py", "\"a,ö\",x"]):
    print(fila, [len(c) for c in fila])
out2 = Salida()
_csv.writer(out2).writerow(["café", "日本", "🐍"])
print(repr("".join(out2.partes)))
