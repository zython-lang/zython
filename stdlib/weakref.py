"""weakref: references to objects.

A compiled program manages memory by ownership, so a reference made here
keeps its object reachable: `ref(obj)()` gives the object back,
`WeakValueDictionary`, `WeakKeyDictionary` and `WeakSet` behave as the plain
containers, and `finalize` runs its callback when it is called. The
primitives (`ref`, `proxy`, ...) are `_weakref`'s, as in CPython.
"""

from _weakref import (getweakrefcount, getweakrefs, ref, proxy,
                      CallableProxyType, ProxyType, ReferenceType,
                      _remove_dead_weakref)


class WeakMethod(ref):
    """A reference to a bound method."""
    pass


class WeakValueDictionary(dict):
    """A dict whose values would be weak references."""

    def valuerefs(self):
        return [ref(v) for v in self.values()]

    def itervaluerefs(self):
        return iter(self.valuerefs())


class WeakKeyDictionary(dict):
    """A dict whose keys would be weak references."""

    def keyrefs(self):
        return [ref(k) for k in self.keys()]


class WeakSet(set):
    """A set of objects held by weak references."""
    pass


class finalize:
    """`finalize(obj, func, *args)`: `func(*args)` once, when called."""

    def __init__(self, obj, func, *args, **kwargs):
        self._func = func
        self._args = args
        self._kwargs = kwargs
        self.alive = True
        self.atexit = True

    def __call__(self):
        if not self.alive:
            return None
        self.alive = False
        return self._func(*self._args, **self._kwargs)

    def detach(self):
        if not self.alive:
            return None
        self.alive = False
        return (None, self._func, self._args, self._kwargs)

    def peek(self):
        if not self.alive:
            return None
        return (None, self._func, self._args, self._kwargs)
