"""HMAC (RFC 2104): keyed hashing for message authentication (`hmac`).

`new`, `HMAC` (`update`, `digest`, `hexdigest`, `copy`, `name`,
`digest_size`, `block_size`), `digest` and `compare_digest`.
"""

import hashlib

__all__ = ["new", "HMAC", "digest", "compare_digest"]

trans_5C = bytes((x ^ 0x5C) for x in range(256))
trans_36 = bytes((x ^ 0x36) for x in range(256))

digest_size = None


_SIZES = {"md5": (16, 64), "sha1": (20, 64), "sha256": (32, 64), "sha512": (64, 128)}


def _new_hash(name):
    if name == "md5":
        return hashlib.md5()
    if name == "sha1":
        return hashlib.sha1()
    if name == "sha256":
        return hashlib.sha256()
    if name == "sha512":
        return hashlib.sha512()
    raise ValueError("unsupported hash type " + name)


def _hash_name(digestmod):
    if digestmod is None:
        raise TypeError("Missing required argument 'digestmod'.")
    if isinstance(digestmod, str):
        return digestmod.lower()
    return str(digestmod(b"").name).lower()


class HMAC:
    """An HMAC object: `update` it with the message, then `digest`."""

    blocksize = 64

    def __init__(self, key, msg=None, digestmod=None):
        name = _hash_name(digestmod)
        self._name = name
        inner = _new_hash(name)
        outer = _new_hash(name)
        self.digest_size = _SIZES[name][0]
        self.block_size = _SIZES[name][1]
        k = bytes(key)
        if len(k) > self.block_size:
            h = _new_hash(name)
            h.update(k)
            k = h.digest()
        k = k + b"\x00" * (self.block_size - len(k))
        outer.update(bytes(b ^ 0x5C for b in k))
        inner.update(bytes(b ^ 0x36 for b in k))
        self._inner = inner
        self._outer = outer
        if msg is not None:
            self.update(msg)

    @property
    def name(self):
        return "hmac-" + self._name

    def update(self, msg):
        self._inner.update(bytes(msg))

    def copy(self):
        other = HMAC(b"", None, self._name)
        other._inner = self._inner.copy()
        other._outer = self._outer.copy()
        return other

    def _current(self):
        h = self._outer.copy()
        h.update(self._inner.digest())
        return h

    def digest(self):
        return self._current().digest()

    def hexdigest(self):
        return self._current().hexdigest()


def new(key, msg=None, digestmod=None):
    """A new HMAC object."""
    return HMAC(key, msg, digestmod)


def digest(key, msg, digest):
    """The HMAC of `msg` with `key`, in one call."""
    return HMAC(key, msg, digest).digest()


def compare_digest(a, b):
    """`a == b` in time that does not depend on where they differ."""
    if isinstance(a, str) and isinstance(b, str):
        a = a.encode()
        b = b.encode()
    x = bytes(a)
    y = bytes(b)
    if len(x) != len(y):
        return False
    r = 0
    for i in range(len(x)):
        r |= x[i] ^ y[i]
    return r == 0
