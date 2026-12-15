"""typing: the names used in type hints (`List[int]`, `Optional[str]`...).

Zython reads annotations at compile time, so these names only have to exist:
they are what `from typing import ...` binds. `cast`, `TypeVar`, `NewType`,
`overload`, `final` and `TYPE_CHECKING` behave as in CPython.
"""

TYPE_CHECKING = False

import sys as _sys


class _SpecialForm:
    """`Optional`, `Union`, `List`...: subscripted where code runs
    (`Optional[int]`, an annotation evaluated), what CPython gives for them:
    `int | None`, `list[int]`."""

    def __init__(self, name, origin=None):
        self._name = name
        self._origin = origin

    def __repr__(self):
        return "typing." + self._name

    def __getitem__(self, params):
        if self._name == "Optional":
            return params | None
        if self._name == "Union":
            if not isinstance(params, tuple):
                return params
            out = params[0]
            for p in params[1:]:
                out = out | p
            return out
        return _sys.__zy_typing_alias("typing." + self._name, self._origin, params)


List = _SpecialForm("List", list)
Dict = _SpecialForm("Dict", dict)
Set = _SpecialForm("Set", set)
FrozenSet = _SpecialForm("FrozenSet", frozenset)
Tuple = _SpecialForm("Tuple", tuple)
Type = _SpecialForm("Type", type)
Optional = _SpecialForm("Optional")
Union = _SpecialForm("Union")

Any = "Any"
AnyStr = "AnyStr"
NoReturn = "NoReturn"
Never = "Never"
Self = "Self"
LiteralString = "LiteralString"
Callable = "Callable"
Iterable = "Iterable"
Iterator = "Iterator"
Generator = "Generator"
AsyncIterator = "AsyncIterator"
AsyncIterable = "AsyncIterable"
AsyncGenerator = "AsyncGenerator"
Awaitable = "Awaitable"
Coroutine = "Coroutine"
Sequence = "Sequence"
MutableSequence = "MutableSequence"
Mapping = "Mapping"
MutableMapping = "MutableMapping"
AbstractSet = "AbstractSet"
MutableSet = "MutableSet"
Collection = "Collection"
Container = "Container"
Hashable = "Hashable"
Sized = "Sized"
Reversible = "Reversible"
SupportsInt = "SupportsInt"
SupportsFloat = "SupportsFloat"
SupportsAbs = "SupportsAbs"
SupportsIndex = "SupportsIndex"
DefaultDict = "DefaultDict"
OrderedDict = "OrderedDict"
Counter = "Counter"
Deque = "Deque"
ChainMap = "ChainMap"
Text = "Text"
Pattern = "Pattern"
Match = "Match"
IO = "IO"
TextIO = "TextIO"
BinaryIO = "BinaryIO"
Literal = "Literal"
Final = "Final"
ClassVar = "ClassVar"
Annotated = "Annotated"
TypeAlias = "TypeAlias"
TypeGuard = "TypeGuard"
Protocol = "Protocol"
Generic = "Generic"
ParamSpec = "ParamSpec"
Concatenate = "Concatenate"
Unpack = "Unpack"
Required = "Required"
NotRequired = "NotRequired"
TypedDict = "TypedDict"
NamedTuple = "NamedTuple"


class TypeVar:
    """A type variable (`T = TypeVar("T")`); prints as `~T`."""

    def __init__(self, name, *constraints, bound=None, covariant=False, contravariant=False):
        self.__name__ = name

    def __repr__(self):
        return "~" + self.__name__


class NewType:
    """A distinct name for a type; at run time calling it returns the value unchanged."""

    def __init__(self, name, tp):
        self.__name__ = name
        self.__supertype__ = tp

    def __call__(self, x):
        return x

    def __repr__(self):
        return f"typing.NewType({self.__name__!r}, {self.__supertype__!r})"


def get_origin(tp):
    """Return the unsubscripted version of a type, or None if not a generic type."""
    if type(tp).__name__ == "UnionType":
        return Union
    return getattr(tp, "__origin__", None)


def get_args(tp):
    """Return type arguments with all substitutions performed, or () if none."""
    args = getattr(tp, "__args__", None)
    if args is None:
        return ()
    return tuple(args)


def cast(typ, val):
    """`val`, unchanged (the cast only informs a type checker)."""
    return val


def overload(func):
    return func


def final(f):
    return f


def override(method, /):
    """Indicate that a method is intended to override a method in a base class
    (PEP 698): sets `__override__` on it when it can."""
    try:
        method.__override__ = True
    except (AttributeError, TypeError):
        # Skip the attribute silently if it is not writable.
        pass
    return method


def no_type_check(f):
    return f


def runtime_checkable(cls):
    return cls


def get_type_hints(obj, globalns=None, localns=None, include_extras=False, *, format=None):
    """The annotations of a function, evaluated (`obj.__annotations__`), with
    `None` as `type(None)`; an annotation that cannot be evaluated here is its
    text."""
    ann = getattr(obj, "__annotations__", None)
    if not ann:
        return {}
    hints = {}
    for name, value in ann.items():
        hints[name] = type(None) if value is None else value
    return hints


def assert_never(arg):
    raise AssertionError("Expected code to be unreachable")


def reveal_type(obj):
    return obj
