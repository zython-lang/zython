import base64
data = b"Zython \xff\x00 base64 test data " * 3
e = base64.b64encode(data)
print(e[:24], base64.b64decode(e) == data)
e = base64.urlsafe_b64encode(data)
print(e[:24], base64.urlsafe_b64decode(e) == data)
e = base64.b32encode(data)
print(e[:24], base64.b32decode(e) == data)
e = base64.b16encode(data)
print(e[:24], base64.b16decode(e) == data)
e = base64.a85encode(data)
print(e[:24], base64.a85decode(e) == data)
e = base64.b85encode(data)
print(e[:24], base64.b85decode(e) == data)
print(base64.standard_b64encode(b"ab"), base64.encodebytes(b"x" * 60), base64.decodebytes(b"eHh4\n"))
print(base64.b64encode(b"\xfb\xff", altchars=b"-_"), base64.b64decode("YQ==", validate=True))
try:
    base64.b64decode("a!b=", validate=True)
except Exception as e:
    print(type(e).__name__)
print(base64.b32hexencode(b"hello"), base64.b32decode(b"NBSWY3DP"), base64.b64decode(b"YWJj"))
