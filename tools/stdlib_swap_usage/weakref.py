import weakref
import _weakref
class K:
    def __init__(self, v):
        self.v = v
k = K(3)
r = weakref.ref(k)
print(r() is k, r().v, isinstance(r, weakref.ReferenceType), weakref.ref is _weakref.ref)
print(weakref.ReferenceType is _weakref.ReferenceType, weakref.getweakrefcount(k) >= 0, isinstance(weakref.getweakrefs(k), list))
p = weakref.proxy(k)
print(p.v, weakref.ProxyType is _weakref.ProxyType, weakref.CallableProxyType is _weakref.CallableProxyType)
d = weakref.WeakValueDictionary()
d["a"] = k
print(d["a"].v, len(d), "a" in d)
f = weakref.finalize(k, print, "finalized")
print(f.alive, f.detach() is not None, f.alive)
