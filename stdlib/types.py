"""types: helper types of the interpreter.

`SimpleNamespace`, `MappingProxyType` (a read-only view of a dict),
`GenericAlias` (what `list[int]` builds; in a compiled program it is the
type itself, which is all annotations need), and the types of functions,
built-in functions, generators, modules and other interpreter objects for
`isinstance` (`isinstance(f, types.FunctionType)`).
"""


# The types of the interpreter's objects, as CPython's `types` takes them:
# what `type()` of one gives (`type(f) is FunctionType`, `dispatch[type(obj)]`).
def _f():
    pass


FunctionType = type(_f)
LambdaType = type(lambda: None)
BuiltinFunctionType = type(len)
BuiltinMethodType = BuiltinFunctionType


class _C:
    def _m(self):
        pass


MethodType = type(_C()._m)


def _g():
    yield 1


GeneratorType = type(_g())


class CoroutineType:
    """The type of coroutine objects."""


class AsyncGeneratorType:
    """The type of asynchronous generator objects."""


class ModuleType:
    """The type of modules."""

    def __init__(self, name, doc=None):
        self.__name__ = name
        self.__doc__ = doc


NoneType = type(None)


class EllipsisType:
    """The type of `...`."""


class NotImplementedType:
    """The type of `NotImplemented`."""


class CodeType:
    """The type of code objects."""


class FrameType:
    """The type of frame objects."""


class TracebackType:
    """The type of traceback objects."""


class CellType:
    """The type of closure cells."""


class MethodWrapperType:
    """The type of bound methods of some built-in types."""


class WrapperDescriptorType:
    """The type of slot wrappers of built-in types."""


class MethodDescriptorType:
    """The type of methods of some built-in types."""


class ClassMethodDescriptorType:
    """The type of class methods of some built-in types."""


class GetSetDescriptorType:
    """The type of getset descriptors of extension types."""


class MemberDescriptorType:
    """The type of member descriptors of extension types."""


class UnionType:
    """The type of `int | str` unions."""


def coroutine(func):
    """Marks a generator-based coroutine: the function as it is."""
    return func


def get_original_bases(cls):
    """The bases a class was declared with."""
    return cls.__bases__


# Creating classes dynamically (CPython's, Lib/types.py).
def new_class(name, bases=(), kwds=None, exec_body=None):
    """Create a class object dynamically using the appropriate metaclass."""
    resolved_bases = resolve_bases(bases)
    meta, ns, kwds = prepare_class(name, resolved_bases, kwds)
    if exec_body is not None:
        exec_body(ns)
    if resolved_bases is not bases:
        ns['__orig_bases__'] = bases
    return meta(name, resolved_bases, ns, **kwds)

def resolve_bases(bases):
    """Resolve MRO entries dynamically as specified by PEP 560."""
    new_bases = list(bases)
    updated = False
    shift = 0
    for i, base in enumerate(bases):
        if isinstance(base, type):
            continue
        if not hasattr(base, "__mro_entries__"):
            continue
        new_base = base.__mro_entries__(bases)
        updated = True
        if not isinstance(new_base, tuple):
            raise TypeError("__mro_entries__ must return a tuple")
        else:
            new_bases[i+shift:i+shift+1] = new_base
            shift += len(new_base) - 1
    if not updated:
        return bases
    return tuple(new_bases)

def prepare_class(name, bases=(), kwds=None):
    """Call the __prepare__ method of the appropriate metaclass.

    Returns (metaclass, namespace, kwds) as a 3-tuple

    *metaclass* is the appropriate metaclass
    *namespace* is the prepared class namespace
    *kwds* is an updated copy of the passed in kwds argument with any
    'metaclass' entry removed. If no kwds argument is passed in, this will
    be an empty dict.
    """
    if kwds is None:
        kwds = {}
    else:
        kwds = dict(kwds) # Don't alter the provided mapping
    if 'metaclass' in kwds:
        meta = kwds.pop('metaclass')
    else:
        if bases:
            meta = type(bases[0])
        else:
            meta = type
    if isinstance(meta, type):
        # when meta is a type, we first determine the most-derived metaclass
        # instead of invoking the initial candidate directly
        meta = _calculate_meta(meta, bases)
    if hasattr(meta, '__prepare__'):
        ns = meta.__prepare__(name, bases, **kwds)
    else:
        ns = {}
    return meta, ns, kwds

def _calculate_meta(meta, bases):
    """Calculate the most derived metaclass."""
    winner = meta
    for base in bases:
        base_meta = type(base)
        if issubclass(winner, base_meta):
            continue
        if issubclass(base_meta, winner):
            winner = base_meta
            continue
        # else:
        raise TypeError("metaclass conflict: "
                        "the metaclass of a derived class "
                        "must be a (non-strict) subclass "
                        "of the metaclasses of all its bases")
    return winner


def GenericAlias(origin, args=None):
    return origin


class SimpleNamespace:
    """An object whose attributes are the keyword arguments it was built with."""

    def __init__(self, **kwargs):
        for k in kwargs:
            setattr(self, k, kwargs[k])

    def __repr__(self):
        parts = []
        for k in vars(self):
            parts.append(k + "=" + repr(getattr(self, k)))
        return "namespace(" + ", ".join(parts) + ")"

    def __eq__(self, other):
        return vars(self) == vars(other)


class mappingproxy:
    """A read-only view of a mapping: it sees later changes to it."""

    def __init__(self, mapping):
        self._m = mapping

    def __getitem__(self, key):
        return self._m[key]

    def get(self, key, default=None):
        return self._m.get(key, default)

    def __contains__(self, key):
        return key in self._m

    def __len__(self):
        return len(self._m)

    def __iter__(self):
        return iter(list(self._m.keys()))

    def keys(self):
        return self._m.keys()

    def values(self):
        return self._m.values()

    def items(self):
        return self._m.items()

    def copy(self):
        return dict(self._m)

    def __repr__(self):
        return "mappingproxy(" + repr(self._m) + ")"

    def __str__(self):
        return str(self._m)


# (Python's name for the type is `mappingproxy`.)
MappingProxyType = mappingproxy


class DynamicClassAttribute:
    """Route attribute access on a class to __getattr__.

    This is a descriptor, used to define attributes that act differently
    when accessed through an instance and through a class.  Instance access
    remains normal, but access to an attribute through a class will be
    routed to the class's __getattr__ method; this is done by raising
    AttributeError.

    This allows one to have properties active on an instance, and have
    virtual attributes on the class with the same name.  (Enum used this
    between Python versions 3.4 - 3.9 .)

    Subclass from this to use a different method of accessing virtual
    attributes and still be treated properly by the inspect module.  (Enum
    uses this since Python 3.10 .)

    """
    def __init__(self, fget=None, fset=None, fdel=None, doc=None):
        self.fget = fget
        self.fset = fset
        self.fdel = fdel
        # next two lines make DynamicClassAttribute act the same as property
        self.__doc__ = doc or fget.__doc__
        self.overwrite_doc = doc is None
        # support for abstract methods
        self.__isabstractmethod__ = bool(getattr(fget, '__isabstractmethod__', False))

    def __get__(self, instance, ownerclass=None):
        if instance is None:
            if self.__isabstractmethod__:
                return self
            raise AttributeError()
        elif self.fget is None:
            raise AttributeError("unreadable attribute")
        return self.fget(instance)

    def __set__(self, instance, value):
        if self.fset is None:
            raise AttributeError("can't set attribute")
        self.fset(instance, value)

    def __delete__(self, instance):
        if self.fdel is None:
            raise AttributeError("can't delete attribute")
        self.fdel(instance)

    def getter(self, fget):
        fdoc = fget.__doc__ if self.overwrite_doc else None
        result = type(self)(fget, self.fset, self.fdel, fdoc or self.__doc__)
        result.overwrite_doc = self.overwrite_doc
        return result

    def setter(self, fset):
        result = type(self)(self.fget, fset, self.fdel, self.__doc__)
        result.overwrite_doc = self.overwrite_doc
        return result

    def deleter(self, fdel):
        result = type(self)(self.fget, self.fset, fdel, self.__doc__)
        result.overwrite_doc = self.overwrite_doc
        return result
