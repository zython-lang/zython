import uuid

u = uuid.UUID("12345678-1234-5678-1234-567812345678")
print(u, u.hex, u.version, u.int, u.bytes[:4], u.urn)
print(uuid.uuid5(uuid.NAMESPACE_DNS, "example.com"), uuid.uuid3(uuid.NAMESPACE_URL, "x"))
print(len(str(uuid.uuid4())), uuid.uuid4().version, uuid.UUID(int=5), u == uuid.UUID(hex=u.hex))
