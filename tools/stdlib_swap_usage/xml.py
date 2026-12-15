import xml.dom.minidom
import xml.etree.ElementTree as ET
from xml.etree.ElementTree import Element, SubElement, tostring, fromstring, ElementTree, parse

root = fromstring("<a x='1'><b>t1</b><b y='2'>t2<c/></b><!-- c --></a>")
print(root.tag, root.attrib, [b.text for b in root.findall("b")], root.find("b/c").tag, root.get("x"))
e = Element("r", id="7")
s = SubElement(e, "kid")
s.text = "v & <w>"
s.set("k", "q\"")
print(tostring(e).decode(), tostring(e, encoding="unicode", short_empty_elements=False))
print([x.tag for x in root.iter()], list(root.itertext()), len(root))
tree = ElementTree(root)
print(tree.getroot().tag, root.findtext("b"), root.findall(".//c")[0].tag)
d = xml.dom.minidom.parseString("<p a='b'><q>text</q></p>")
print(d.documentElement.tagName, d.getElementsByTagName("q")[0].firstChild.data, d.documentElement.getAttribute("a"))
print(d.toxml())
try:
    fromstring("<a><b></a>")
except ET.ParseError as ex:
    print("ParseError")
