"""uuid: universally unique identifiers (RFC 4122)."""

import os
import hashlib

RESERVED_NCS = "reserved for NCS compatibility"
RFC_4122 = "specified in RFC 4122"
RESERVED_MICROSOFT = "reserved for Microsoft compatibility"
RESERVED_FUTURE = "reserved for future definition"


class UUID:
    """A 128-bit identifier."""

    def __init__(self, hex=None, bytes=None, int=None, version=None):
        v = 0
        if hex is not None:
            h = hex.replace("urn:", "").replace("uuid:", "").strip("{}").replace("-", "")
            if len(h) != 32:
                raise ValueError("badly formed hexadecimal UUID string")
            v = _int(h, 16)
        elif bytes is not None:
            if len(bytes) != 16:
                raise ValueError("bytes is not a 16-char string")
            for b in bytes:
                v = (v << 8) | b
        elif int is not None:
            v = int
        else:
            raise TypeError("one of the hex, bytes, bytes_le, fields, or int arguments must be given")
        if version is not None:
            v = v & ~(0xc000 << 48)
            v = v | (0x8000 << 48)
            v = v & ~(0xf000 << 64)
            v = v | (version << 76)
        self.int = v

    @property
    def hex(self):
        return format(self.int, "032x")

    @property
    def bytes(self):
        out = []
        for k in range(16):
            out.append((self.int >> (8 * (15 - k))) & 255)
        return _bytes(out)

    @property
    def version(self):
        if self.variant == RFC_4122:
            return (self.int >> 76) & 0xf
        return None

    @property
    def variant(self):
        if not self.int & (0x8000 << 48):
            return RESERVED_NCS
        if not self.int & (0x4000 << 48):
            return RFC_4122
        if not self.int & (0x2000 << 48):
            return RESERVED_MICROSOFT
        return RESERVED_FUTURE

    @property
    def urn(self):
        return "urn:uuid:" + str(self)

    def __str__(self):
        h = self.hex
        return h[:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:]

    def __repr__(self):
        return "UUID('" + str(self) + "')"

    def __eq__(self, other):
        return self.int == other.int

    def __lt__(self, other):
        return self.int < other.int

    def __hash__(self):
        return hash(self.int)


def _int(s, base):
    return int(s, base)


def _bytes(xs):
    return bytes(xs)


def uuid4():
    """A random UUID."""
    return UUID(bytes=os.urandom(16), version=4)


def _hashed(namespace, name, algo, version):
    data = namespace.bytes + name.encode("utf-8")
    if algo == "md5":
        digest = hashlib.md5(data).digest()
    else:
        digest = hashlib.sha1(data).digest()
    return UUID(bytes=digest[:16], version=version)


def uuid3(namespace, name):
    """A UUID from the MD5 of a namespace UUID and a name."""
    return _hashed(namespace, name, "md5", 3)


def uuid5(namespace, name):
    """A UUID from the SHA-1 of a namespace UUID and a name."""
    return _hashed(namespace, name, "sha1", 5)


NAMESPACE_DNS = UUID("6ba7b810-9dad-11d1-80b4-00c04fd430c8")
NAMESPACE_URL = UUID("6ba7b811-9dad-11d1-80b4-00c04fd430c8")
NAMESPACE_OID = UUID("6ba7b812-9dad-11d1-80b4-00c04fd430c8")
NAMESPACE_X500 = UUID("6ba7b814-9dad-11d1-80b4-00c04fd430c8")
