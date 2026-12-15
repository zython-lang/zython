# array y unicodedata reales de CPython: objetos con recolector de ciclos,
# registro en collections.abc y la base de datos de Unicode del módulo.
import array
import unicodedata

a = array.array("i", [3, 1, 4, 1, 5])
a.append(9)
print(a, len(a), a[2], a.tolist())
b = array.array("d", [1.5, 2.25])
print(b.tobytes(), b.itemsize, b.typecode)
a.reverse()
print(a.tolist(), a.count(1), a.index(4))
print(unicodedata.name("ñ"), unicodedata.category("A"), unicodedata.numeric("½"))
print(unicodedata.normalize("NFD", "é") == "é", unicodedata.decimal("٣"))
print(unicodedata.lookup("SNAKE"), unicodedata.east_asian_width("日"))
