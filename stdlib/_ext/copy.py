"""Parts of `copy` written in Python (the rest is native)."""


class Error(Exception):
    pass


error = Error


def replace(obj, /, **changes):
    """A new object like `obj` with the fields in `changes` replaced, made by
    its `__replace__` method (named tuples, dataclasses, dates, ...)."""
    if not hasattr(obj, "__replace__"):
        raise TypeError("replace() does not support " + type(obj).__name__ + " objects")
    return obj.__replace__(**changes)
