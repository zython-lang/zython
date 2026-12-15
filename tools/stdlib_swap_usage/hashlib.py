import hashlib

print(hashlib.md5(b"abc").hexdigest())
print(hashlib.sha1(b"abc").hexdigest())
print(hashlib.sha256(b"abc").hexdigest())
h = hashlib.sha512()
h.update(b"a")
h.update(b"bc")
print(h.hexdigest()[:32], h.digest_size, h.block_size, h.name)
print(hashlib.new("sha224", b"abc").hexdigest(), hashlib.blake2b(b"abc", digest_size=8).hexdigest())
print(hashlib.sha3_256(b"abc").hexdigest()[:16], "sha256" in hashlib.algorithms_available)
