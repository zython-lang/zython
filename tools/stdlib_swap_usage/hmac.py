import hmac
import hashlib

print(hmac.new(b"key", b"msg", "sha256").hexdigest())
print(hmac.new(b"key", b"msg", hashlib.md5).hexdigest())
print(hmac.compare_digest(b"abc", b"abc"), hmac.compare_digest("a", "b"))
h = hmac.new(b"k", digestmod="sha1")
h.update(b"a")
h.update(b"b")
print(h.hexdigest(), h.digest_size, h.name)
print(hmac.digest(b"k", b"ab", "sha1") == h.digest())
