"""Parts of `hashlib` written in Python (the rest is native)."""
import hashlib

# The algorithms this hashlib has: CPython's guaranteed ones.
algorithms_guaranteed = frozenset((
    "md5", "sha1", "sha224", "sha256", "sha384", "sha512",
    "sha3_224", "sha3_256", "sha3_384", "sha3_512",
    "shake_128", "shake_256", "blake2b", "blake2s",
))
algorithms_available = set(algorithms_guaranteed)


def new(name, data=None, **kwargs):
    """A hash object of the algorithm `name` (as `hashlib.sha256(data)`);
    the keyword arguments are the constructor's."""
    n = name.lower()
    if n == "md5":
        return hashlib.md5(**kwargs) if data is None else hashlib.md5(data, **kwargs)
    if n == "sha1":
        return hashlib.sha1(**kwargs) if data is None else hashlib.sha1(data, **kwargs)
    if n == "sha224":
        return hashlib.sha224(**kwargs) if data is None else hashlib.sha224(data, **kwargs)
    if n == "sha256":
        return hashlib.sha256(**kwargs) if data is None else hashlib.sha256(data, **kwargs)
    if n == "sha384":
        return hashlib.sha384(**kwargs) if data is None else hashlib.sha384(data, **kwargs)
    if n == "sha512":
        return hashlib.sha512(**kwargs) if data is None else hashlib.sha512(data, **kwargs)
    if n == "sha3_224":
        return hashlib.sha3_224(**kwargs) if data is None else hashlib.sha3_224(data, **kwargs)
    if n == "sha3_256":
        return hashlib.sha3_256(**kwargs) if data is None else hashlib.sha3_256(data, **kwargs)
    if n == "sha3_384":
        return hashlib.sha3_384(**kwargs) if data is None else hashlib.sha3_384(data, **kwargs)
    if n == "sha3_512":
        return hashlib.sha3_512(**kwargs) if data is None else hashlib.sha3_512(data, **kwargs)
    if n == "shake_128":
        return hashlib.shake_128(**kwargs) if data is None else hashlib.shake_128(data, **kwargs)
    if n == "shake_256":
        return hashlib.shake_256(**kwargs) if data is None else hashlib.shake_256(data, **kwargs)
    if n == "blake2b":
        return hashlib.blake2b(**kwargs) if data is None else hashlib.blake2b(data, **kwargs)
    if n == "blake2s":
        return hashlib.blake2s(**kwargs) if data is None else hashlib.blake2s(data, **kwargs)
    raise ValueError("unsupported hash type " + name)


def file_digest(fileobj, digest, /, *, _bufsize=2**18):
    """The hash of a binary file object's contents; `digest` is a name or a
    constructor."""
    if isinstance(digest, str):
        digestobj = new(digest)
    else:
        digestobj = digest()
    while True:
        data = fileobj.read(_bufsize)
        if not data:
            break
        digestobj.update(data)
    return digestobj
