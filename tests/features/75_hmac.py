# hmac against hashlib: new, update, digest, hexdigest, copy, compare_digest.
import hashlib
import hmac
for alg in ("sha256", "sha1", "md5", "sha512"):
    h = hmac.new(b"key", b"The quick brown fox", alg)
    print(alg, h.hexdigest(), h.digest_size, h.name)
h = hmac.new(b"k" * 100, digestmod="sha256")
h.update(b"a")
c = h.copy()
c.update(b"b")
print(h.hexdigest(), c.hexdigest())
print(hmac.digest(b"key", b"msg", "sha256").hex())
print(hmac.compare_digest(b"abc", b"abc"), hmac.compare_digest(b"abc", b"abd"), hmac.compare_digest("x", "x"))
print(hmac.new(b"key", b"msg", hashlib.sha256).hexdigest())
