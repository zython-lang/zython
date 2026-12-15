"""_weakref: the primitives `weakref` builds on.

A compiled program manages memory by ownership, so a reference made here
keeps its object reachable: `ref(obj)()` gives the object back, and a proxy
is the object itself.
"""

__zy_c_module__ = True


class ref:
    """`ref(obj)`: calling it gives `obj`."""

    def __init__(self, obj, callback=None):
        self._obj = obj
        self._callback = callback

    def __call__(self):
        return self._obj

    def __eq__(self, other):
        if isinstance(other, ref):
            return self._obj is other._obj
        return False

    def __hash__(self):
        return id(self._obj)

    def __repr__(self):
        return "<weakref at 0x%x; to '%s'>" % (id(self), type(self._obj).__name__)


ReferenceType = ref


class ProxyType:
    """The type of a proxy to an object that is not callable."""


class CallableProxyType:
    """The type of a proxy to a callable object."""


def proxy(obj, callback=None):
    """The object itself stands for its proxy."""
    return obj


def getweakrefcount(obj):
    return 0


def getweakrefs(obj):
    return []


def _remove_dead_weakref(dct, key):
    """A reference here never goes dead: there is nothing to remove."""
    return None
