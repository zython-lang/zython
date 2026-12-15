import xml.parsers.expat

events = []
p = xml.parsers.expat.ParserCreate()
p.StartElementHandler = lambda name, attrs: events.append(("start", name, sorted(attrs.items())))
p.EndElementHandler = lambda name: events.append(("end", name))
p.CharacterDataHandler = lambda data: events.append(("data", data))
p.Parse(b'<root a="1"><item>x &amp; y</item><empty/></root>', True)
print(events)
try:
    xml.parsers.expat.ParserCreate().Parse(b"<a><b></a>", True)
except xml.parsers.expat.ExpatError as e:
    print("ExpatError", e, e.code, e.lineno, e.offset, xml.parsers.expat.ErrorString(e.code))
