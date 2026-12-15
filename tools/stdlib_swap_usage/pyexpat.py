import pyexpat

p = pyexpat.ParserCreate()
ev = []
p.StartElementHandler = lambda n, a: ev.append(("s", n, sorted(a.items())))
p.EndElementHandler = lambda n: ev.append(("e", n))
p.CharacterDataHandler = lambda d: ev.append(("c", d))
p.Parse(b'<a x="1"><b>hi</b></a>', True)
print(ev)
try:
    pyexpat.ParserCreate().Parse(b"<a>", True)
except pyexpat.ExpatError as ex:
    print("ExpatError")
