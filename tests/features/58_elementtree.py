import io
import os
import tempfile
import xml.etree.ElementTree as ET
from xml.etree.ElementTree import ParseError

def err(e):
    print(type(e).__name__, "|", e)

DOC = """<?xml version="1.0"?>
<catalog xmlns:dc="http://purl.org/dc/elements/1.1/" id="c1">
  <!-- books -->
  <book id="b1" lang="en"><title>Dune &amp; more</title><dc:creator>Herbert</dc:creator><price>9.5</price></book>
  <book id="b2"><title>Emma</title><price>7</price><?note keep?></book>
  <misc><![CDATA[a < b]]>tail<item n="1"/><item n="2">two</item><item n="3"/></misc>
</catalog>
"""
root = ET.fromstring(DOC)
print(root.tag, root.attrib, len(root), root.text.strip() == "", root.tail)
print([c.tag for c in root], root[0].get("id"), root[-1].tag, [b.get("id") for b in root[0:2]])
print(root.find("book/title").text, root.findtext("book[@id='b2']/title"), root.findtext("nope", "dflt"))
print(len(root.findall("book")), len(root.findall(".//item")), [e.get("n") for e in root.iter("item")])
print(root.find("book[2]").get("id"), root.find("book[last()]").get("id"), root.find("misc/item[@n='2']").text)
print(root.find("misc/item[.='two']").get("n"), root.find("*/title").text, root.find(".//price/..").tag)
print(root.find("book/{http://purl.org/dc/elements/1.1/}creator").text, [e.tag for e in root.iter() if e.tag.startswith("{")])
print(root.find("book/dc:creator", {"dc": "http://purl.org/dc/elements/1.1/"}).text, root.find("book[title]").get("id"))
print(list(root[0].itertext()), "".join(root.find("misc").itertext()), root.find("misc").text)
print(ET.tostring(root[1]), ET.tostring(root[1], encoding="unicode"))
print(ET.tostring(root.find("misc")))
print(ET.tostring(root, encoding="unicode", method="text").split())
b = root.find("book")
print(b.keys(), b.items(), b.get("zz"), b.get("zz", "d"), "lang" in b.attrib)
b.set("lang", "fr"); b.set("new", "<&\">\n")
print(ET.tostring(b, encoding="unicode"))

e = ET.Element("root", {"a": "1"}, b="2")
c = ET.SubElement(e, "child", name="x")
c.text = "hi & <bye>"
c.tail = "\n"
ET.SubElement(e, "empty")
e.append(ET.Comment(" note "))
e.extend([ET.PI("target", "data"), ET.Element("last")])
e.insert(0, ET.Element("first"))
print(ET.tostring(e), len(e), [x.tag for x in e][:3])
print(ET.tostring(e, short_empty_elements=False, encoding="unicode"))
e.remove(e[0])
del e[-1]
e[0] = ET.Element("swapped")
print(ET.tostring(e, encoding="unicode"), e.makeelement("z", {"k": "v"}).attrib)
e.clear()
print(ET.tostring(e, encoding="unicode"), e.attrib, e.text, len(e))

ET.register_namespace("dc", "http://purl.org/dc/elements/1.1/")
ns = ET.Element("{urn:x}top", {"{urn:y}attr": "v"})
ET.SubElement(ns, "{urn:x}in")
ET.SubElement(ns, "{http://purl.org/dc/elements/1.1/}title").text = "T"
print(ET.tostring(ns, encoding="unicode"))
print(ET.QName("urn:x", "t").text, ET.QName("{urn:x}t") == "{urn:x}t")
print(ET.tostring(ET.Element(ET.QName("urn:x", "t")), encoding="unicode"))

tree = ET.ElementTree(root)
out = io.StringIO()
tree.write(out, encoding="unicode")
print(out.getvalue()[:60])
d = tempfile.mkdtemp()
fn = os.path.join(d, "t.xml")
tree.write(fn, encoding="utf-8", xml_declaration=True)
with open(fn, "rb") as fh:
    print(fh.read()[:70])
print(ET.tostring(ET.fromstring("<a>é€</a>")), ET.tostring(ET.fromstring("<a>é</a>"), encoding="latin-1"))
print(ET.tostring(ET.fromstring("<a>é</a>"), encoding="utf-16")[:12], ET.tostring(ET.fromstring("<a/>"), "unicode", xml_declaration=True))
print(ET.tostringlist(ET.fromstring("<a><b/>x</a>")))

tree.write(fn, encoding="utf-8")
t2 = ET.parse(fn)
print(t2.getroot().tag, len(t2.getroot()), t2.find("book").get("id"), [x.tag for x in t2.iter("title")])
print([(ev, el.tag) for ev, el in ET.iterparse(fn)][:4])
fn2 = os.path.join(d, "n.xml")
with open(fn2, "w") as fh:
    fh.write("<a xmlns='u' xmlns:p='v'><b x='1'/><!--c--></a>")
for ev, el in ET.iterparse(fn2, events=("start", "end", "comment")):
    if ev == "comment":
        print(ev, "special", el.text)
    else:
        print(ev, el.tag, el.text)
os.remove(fn)
os.remove(fn2)
os.rmdir(d)

ET.indent(root, space=" ")
print(ET.tostring(root.find("misc"), encoding="unicode"))
pretty = ET.fromstring("<a><b><c/></b><d>t</d></a>")
ET.indent(pretty)
print(ET.tostring(pretty, encoding="unicode"))
ET.dump(pretty)

tb = ET.TreeBuilder()
tb.start("r", {"k": "v"}); tb.data("x"); tb.start("c", {}); tb.end("c"); tb.data("y"); tb.end("r")
print(ET.tostring(tb.close(), encoding="unicode"))
p = ET.XMLParser()
p.feed("<doc><i>1</i>"); p.feed("<i>2</i></doc>")
dr = p.close()
print(dr.tag, [i.text for i in dr], ET.fromstringlist(["<a>", "<b/>", "</a>"]).tag)
r2, ids = ET.XMLID("<a id='x'><b id='y'/></a>")
print(r2.tag, sorted(ids.keys()))

def bad(text):
    try:
        ET.fromstring(text)
        print("ok", text)
    except ParseError as ex:
        print(ex, ex.position, ex.code)
for text in ["<a></b>", "<a><b></a>", "<a>", "", "<a/><b/>", "<a x=1/>", "<a x='1' x='2'/>", "<a>&foo;</a>", "text", "<p:a/>",
             "<a>&#0;</a>", "<a b></a>", "<a><!-- -- --></a>", "<a><![CDATA[x</a>", "<a>]]></a>"]:
    bad(text)
try:
    ET.fromstring("<a/>").append("x")
except TypeError as ex:
    err(ex)
try:
    root.remove(ET.Element("q"))
except ValueError as ex:
    err(ex)
try:
    print(root[99])
except IndexError as ex:
    err(ex)
try:
    ET.tostring(root, method="bogus")
except ValueError as ex:
    err(ex)
try:
    ET.register_namespace("ns0", "u")
except ValueError as ex:
    err(ex)
try:
    root.find("/x")
except SyntaxError as ex:
    err(ex)
