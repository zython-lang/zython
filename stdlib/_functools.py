"""_functools: what `functools` takes from C in CPython.

In CPython this is C (Modules/_functoolsmodule.c): `reduce`, `cmp_to_key`,
`partial`, `_lru_cache_wrapper` and `Placeholder`, each also written in
Python in functools.py, which uses those when this module lacks them. Only
`cmp_to_key` is here: its Python version makes a class inside the function,
and CPython's own is the `KeyWrapper` object below (one class, called with
the object to wrap).
"""


class KeyWrapper:
    """The key `cmp_to_key(mycmp)` gives: called with an object, its key,
    which compares by `mycmp`."""
    __slots__ = ('cmp', 'obj')

    def __init__(self, cmp, obj=None):
        self.cmp = cmp
        self.obj = obj

    def __call__(self, obj):
        return KeyWrapper(self.cmp, obj)

    def _other(self, other):
        if not isinstance(other, KeyWrapper):
            raise TypeError("other argument must be K instance")
        return other.obj

    def __lt__(self, other):
        return self.cmp(self.obj, self._other(other)) < 0

    def __gt__(self, other):
        return self.cmp(self.obj, self._other(other)) > 0

    def __eq__(self, other):
        return self.cmp(self.obj, self._other(other)) == 0

    def __le__(self, other):
        return self.cmp(self.obj, self._other(other)) <= 0

    def __ge__(self, other):
        return self.cmp(self.obj, self._other(other)) >= 0

    __hash__ = None


def cmp_to_key(mycmp):
    """Convert a cmp= function into a key= function."""
    return KeyWrapper(mycmp)
