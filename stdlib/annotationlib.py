"""annotationlib: helpers for introspecting annotations (a minimal part).

A stand-in until CPython's own `annotationlib.py` compiles: it needs `ast`,
which needs the C modules `_tokenize` and `_imp`. When those exist, this
file is replaced by the original. What is here is copied from CPython
3.14.7 `Lib/` unchanged; what is not here is not available yet (reading it
is an AttributeError). `ForwardRef` is a reduced stand-in: the name and
`__forward_arg__`, what code that only tests for it (`isinstance(x,
ForwardRef)`, functools.singledispatch) needs.
"""

import enum


class Format(enum.IntEnum):
    VALUE = 1
    VALUE_WITH_FAKE_GLOBALS = 2
    FORWARDREF = 3
    STRING = 4


class ForwardRef:
    """A reference to a name not evaluated yet (reduced: its text)."""

    def __init__(self, arg, *, module=None, owner=None, is_argument=True, is_class=False):
        if not isinstance(arg, str):
            raise TypeError(f"Forward reference must be a string -- got {arg!r}")
        self.__forward_arg__ = arg
        self.__forward_module__ = module

    def __repr__(self):
        return f"ForwardRef({self.__forward_arg__!r})"


def call_annotate_function(annotate, format, *, owner=None):
    """Call an `__annotate__` function in `format`. (Reduced: for
    `Format.STRING` the texts the compiler keeps with an annotate function
    it made, `__zy_texts__`, in place of CPython's fake globals; for
    `Format.FORWARDREF` a name not defined yet is its `ForwardRef`.)"""
    if format == Format.STRING:
        try:
            return annotate(format)
        except NotImplementedError:
            texts = getattr(annotate, "__zy_texts__", None)
            if texts is None:
                raise
            return dict(texts)
    if format == Format.FORWARDREF:
        try:
            return annotate(Format.VALUE)
        except NameError:
            texts = getattr(annotate, "__zy_texts__", {})
            return {k: ForwardRef(v, owner=owner) for k, v in texts.items()}
    return annotate(format)


def type_repr(value):
    """Convert a Python value to a format suitable for use with the STRING format.

    This is intended as a helper for tools that support the STRING format but do
    not have access to the code that originally produced the annotations. It uses
    repr() for most objects.

    """
    if isinstance(value, type) or callable(value) and hasattr(value, "__qualname__"):
        if value.__module__ == "builtins":
            return value.__qualname__
        return f"{value.__module__}.{value.__qualname__}"
    if value is ...:
        return "..."
    return repr(value)


def annotations_to_string(annotations):
    """Convert an annotation dict containing values to approximately the STRING format.

    Always returns a fresh a dictionary.
    """
    return {
        n: t if isinstance(t, str) else type_repr(t)
        for n, t in annotations.items()
    }


def _get_and_call_annotate(obj, format):
    """Get the __annotate__ function and call it.

    May not return a fresh dictionary.
    """
    annotate = getattr(obj, "__annotate__", None)
    if annotate is not None:
        ann = call_annotate_function(annotate, format, owner=obj)
        if not isinstance(ann, dict):
            raise ValueError(f"{obj!r}.__annotate__ returned a non-dict")
        return ann
    return None


def _get_dunder_annotations(obj):
    """Return the annotations for an object, checking that it is a dictionary.

    Does not return a fresh dictionary.
    """
    ann = getattr(obj, "__annotations__", None)
    if ann is None:
        return None
    if not isinstance(ann, dict):
        raise ValueError(f"{obj!r}.__annotations__ is neither a dict nor None")
    return ann


def get_annotations(
    obj, *, globals=None, locals=None, eval_str=False, format=Format.VALUE
):
    """Compute the annotations dict for an object (CPython's, without the
    `eval_str` evaluation of stringized annotations)."""
    if eval_str and format != Format.VALUE:
        raise ValueError("eval_str=True is only supported with format=Format.VALUE")
    if format == Format.VALUE:
        ann = _get_dunder_annotations(obj)
        if ann is None:
            ann = _get_and_call_annotate(obj, format)
    elif format == Format.FORWARDREF:
        try:
            ann = _get_dunder_annotations(obj)
        except Exception:
            ann = None
        if ann is not None:
            return dict(ann)
        ann = _get_and_call_annotate(obj, format)
        if ann is None:
            ann = _get_dunder_annotations(obj)
    elif format == Format.STRING:
        ann = _get_and_call_annotate(obj, format)
        if ann is not None:
            return dict(ann)
        ann = _get_dunder_annotations(obj)
        if ann is not None:
            return annotations_to_string(ann)
    elif format == Format.VALUE_WITH_FAKE_GLOBALS:
        raise ValueError("The VALUE_WITH_FAKE_GLOBALS format is for internal use only")
    else:
        raise ValueError(f"Unsupported format {format!r}")
    if ann is None:
        if isinstance(obj, type) or callable(obj):
            return {}
        raise TypeError(f"{obj!r} does not have annotations")
    if not ann:
        return {}
    return dict(ann)
