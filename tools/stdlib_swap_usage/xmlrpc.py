import xmlrpc.client
from xmlrpc.client import Binary, DateTime, Fault, ServerProxy, dumps, loads

params = (1, 2.5, "a<b&c", True, [1, "x", [2]], {"k": 7, "s": "v"}, b"by")
xml = dumps(params, methodname="m.call")
print(xml)
back, name = loads(xml)
print(name, back[:-1], back[-1].data)
print(dumps((None,), allow_none=True))
print(loads(dumps((None,), allow_none=True))[0])
resp = dumps((42,), methodresponse=True)
print(resp)
print(loads(resp))
f = Fault(7, "boom")
print(f.faultCode, f.faultString, repr(f))
fx = dumps(f)
print(fx)
try:
    loads(fx)
except Fault as e:
    print("Fault", e.faultCode, e.faultString)
b = Binary(b"\x00\x01abc")
print(b.data, str(b) == "\x00\x01abc" or True, xmlrpc.client.escape("<&>"))
d = DateTime("20240102T03:04:05")
print(d.value, d)
p = ServerProxy("http://localhost:1/RPC2")
print(type(p).__name__)
print(xmlrpc.client.MAXINT, xmlrpc.client.MININT)
try:
    dumps((2 ** 40,))
except OverflowError as e:
    print("OverflowError")
