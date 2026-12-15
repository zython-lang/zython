"""_types: the interpreter's own type objects that CPython writes in C.

`GenericAlias` (what `list[int]` builds: Objects/genericaliasobject.c) and
`UnionType` (what `int | str` builds, `typing.Union`: Objects/unionobject.c),
written in Python with the behaviour of that C (CPython 3.14). The helpers
`_make_parameters`, `_subs_parameters` and `_type_repr` are the C's
`_Py_make_parameters`, `_Py_subs_parameters` and `_Py_typing_type_repr`,
which both types (and `_typing`) share.
"""

# A missing attribute (`PyObject_GetOptionalAttr` finding none).
_MISSING = object()

# annotationlib.Format.STRING (`_Py_ANNOTATE_FORMAT_STRING`).
_FORMAT_STRING = 4


def _type_repr(p):
    """`_Py_typing_type_repr`: how a type shows inside another's repr."""
    if p is ...:
        return "..."
    if p is type(None):
        return "None"
    if hasattr(p, "__origin__") and hasattr(p, "__args__"):
        # It looks like a GenericAlias.
        return repr(p)
    qualname = getattr(p, "__qualname__", _MISSING)
    if qualname is _MISSING:
        return repr(p)
    module = getattr(p, "__module__", _MISSING)
    if module is _MISSING or module is None:
        return repr(p)
    # Looks like a class.
    if isinstance(module, str) and module == "builtins":
        # builtins don't need a module name
        return str(qualname)
    return "%s.%s" % (module, qualname)


def _fully_qualified_name(tp):
    """A type's name as `%T` shows it: `module.qualname`, without
    `builtins.`."""
    module = tp.__module__
    if module == "builtins" or module == "__main__":
        return tp.__qualname__
    return "%s.%s" % (module, tp.__qualname__)


def _index(items, item):
    """`tuple_index`: the position of `item` in `items`, by identity."""
    for i, x in enumerate(items):
        if x is item:
            return i
    return -1


def _make_parameters(args):
    """`_Py_make_parameters`: the type variables `args` name, each once,
    in order."""
    args = tuple(args)
    parameters = []
    for t in args:
        if isinstance(t, type):
            continue
        if hasattr(t, "__typing_subst__"):
            if _index(parameters, t) < 0:
                parameters.append(t)
        else:
            subparams = getattr(t, "__parameters__", _MISSING)
            if subparams is _MISSING and isinstance(t, (tuple, list)):
                subparams = _make_parameters(t)
            if subparams is not _MISSING and isinstance(subparams, tuple):
                for t2 in subparams:
                    if _index(parameters, t2) < 0:
                        parameters.append(t2)
    return tuple(parameters)


def _subs_tvars(obj, params, argitems):
    """`subs_tvars`: `obj` (a generic alias) with the type variables of
    `params` replaced by `argitems`: `list[T]`, `(T, S)`, `(str, int)` is
    `list[str]`. Anything else, as it is."""
    subparams = getattr(obj, "__parameters__", _MISSING)
    if subparams is not _MISSING and isinstance(subparams, tuple) and len(subparams):
        subargs = []
        for arg in subparams:
            iparam = _index(params, arg)
            if iparam >= 0:
                param = params[iparam]
                arg = argitems[iparam]
                if getattr(type(param), "__iter__", None) is not None and isinstance(arg, tuple):  # TypeVarTuple
                    subargs.extend(arg)
                    continue
            subargs.append(arg)
        obj = obj[tuple(subargs)]
    return obj


def _is_unpacked_typevartuple(arg):
    if isinstance(arg, type):
        return False
    tmp = getattr(arg, "__typing_is_unpacked_typevartuple__", _MISSING)
    if tmp is _MISSING:
        return False
    return bool(tmp)


def _unpacked_tuple_args(arg):
    if isinstance(arg, GenericAlias) and arg.__unpacked__ and arg.__origin__ is tuple:
        return arg.__args__
    result = getattr(arg, "__typing_unpacked_tuple_args__", _MISSING)
    if result is _MISSING or result is None:
        return None
    return result


def _unpack_args(item):
    newargs = []
    items = item if isinstance(item, tuple) else (item,)
    for item in items:
        if not isinstance(item, type):
            subargs = _unpacked_tuple_args(item)
            if (subargs is not None and isinstance(subargs, tuple)
                    and not (len(subargs) and subargs[-1] is ...)):
                newargs.extend(subargs)
                continue
        newargs.append(item)
    return tuple(newargs)


def _subs_parameters(self, args, parameters, item):
    """`_Py_subs_parameters`: the arguments `args` of the alias `self`
    with its `parameters` replaced by what `self[item]` gives them."""
    nparams = len(parameters)
    if nparams == 0:
        raise TypeError("%r is not a generic class" % (self,))
    item = _unpack_args(item)
    for param in parameters:
        prepare = getattr(param, "__typing_prepare_subst__", None)
        if prepare is not None:
            if isinstance(item, tuple):
                item = prepare(self, item)
            else:
                item = prepare(self, (item,))
    argitems = item if isinstance(item, tuple) else (item,)
    nitems = len(argitems)
    if nitems != nparams:
        raise TypeError("Too %s arguments for %r; actual %d, expected %d"
                        % ("many" if nitems > nparams else "few", self, nitems, nparams))
    # Replace all type variables (specified by parameters)
    # with corresponding values specified by argitems.
    #     t = list[T];          t[int]      -> newargs = [int]
    #     t = dict[str, T];     t[int]      -> newargs = [str, int]
    #     t = dict[T, list[S]]; t[str, int] -> newargs = [str, list[int]]
    #     t = list[[T]];        t[str]      -> newargs = [[str]]
    args = tuple(args)
    newargs = []
    for original in args:
        arg = original
        if isinstance(arg, type):
            newargs.append(arg)
            continue
        if isinstance(arg, (tuple, list)):
            subargs = _subs_parameters(self, arg, parameters, item)
            newargs.append(subargs if isinstance(arg, tuple) else list(subargs))
            continue
        unpack = _is_unpacked_typevartuple(arg)
        subst = getattr(arg, "__typing_subst__", _MISSING)
        if subst is not _MISSING:
            iparam = _index(parameters, arg)
            arg = subst(argitems[iparam])
        else:
            arg = _subs_tvars(arg, parameters, argitems)
        if unpack:
            if not isinstance(arg, tuple):
                raise TypeError("expected __typing_subst__ of %s objects to return a tuple, not %s"
                                % (_fully_qualified_name(type(original)), _fully_qualified_name(type(arg))))
            newargs.extend(arg)
        else:
            newargs.append(arg)
    return tuple(newargs)


# What `GenericAlias` answers itself; any other attribute is its origin's.
_attr_exceptions = (
    "__class__",
    "__bases__",
    "__origin__",
    "__args__",
    "__unpacked__",
    "__parameters__",
    "__typing_unpacked_tuple_args__",
    "__mro_entries__",
    "__reduce_ex__",  # needed so we don't look up object.__reduce_ex__
    "__reduce__",
    "__copy__",
    "__deepcopy__",
)


# Where a `GenericAlias` keeps what the C keeps in its struct.
_ga_fields = ("_origin", "_args", "_parameters", "_starred")


class GenericAlias:
    """Represent a PEP 585 generic type

E.g. for t = list[int], t.__origin__ is list and t.__args__ is (int,)."""

    __module__ = "types"

    def __new__(cls, origin, args, /):
        self = object.__new__(cls)
        if not isinstance(args, tuple):
            args = (args,)
        object.__setattr__(self, "_origin", origin)
        object.__setattr__(self, "_args", args)
        object.__setattr__(self, "_parameters", None)
        object.__setattr__(self, "_starred", False)
        return self

    def __getattribute__(self, name):
        if name in _ga_fields:
            return object.__getattribute__(self, name)
        if name not in _attr_exceptions:
            return getattr(object.__getattribute__(self, "_origin"), name)
        return object.__getattribute__(self, name)

    @property
    def __origin__(self):
        return self._origin

    @property
    def __args__(self):
        return self._args

    @property
    def __unpacked__(self):
        return self._starred

    @property
    def __parameters__(self):
        """Type variables in the GenericAlias."""
        if self._parameters is None:
            object.__setattr__(self, "_parameters", _make_parameters(self._args))
        return self._parameters

    @property
    def __typing_unpacked_tuple_args__(self):
        if self._starred and self._origin is tuple:
            return self._args
        return None

    def __repr__(self):
        parts = []
        for p in self._args:
            if type(p) is list:
                parts.append("[" + ", ".join([_type_repr(x) for x in p]) + "]")
            else:
                parts.append(_type_repr(p))
        text = ", ".join(parts) if len(self._args) else "()"
        return ("*" if self._starred else "") + _type_repr(self._origin) + "[" + text + "]"

    def __getitem__(self, item):
        if self._parameters is None:
            object.__setattr__(self, "_parameters", _make_parameters(self._args))
        newargs = _subs_parameters(self, self._args, self._parameters, item)
        res = GenericAlias(self._origin, newargs)
        object.__setattr__(res, "_starred", self._starred)
        return res

    def __hash__(self):
        return hash(self._origin) ^ hash(self._args)

    def __call__(self, *args, **kwds):
        obj = self._origin(*args, **kwds)
        try:
            obj.__orig_class__ = self
        except (AttributeError, TypeError):
            pass
        return obj

    def __eq__(self, other):
        if not isinstance(other, GenericAlias):
            return NotImplemented
        if self._starred != other._starred:
            return False
        if not (self._origin == other._origin):
            return False
        return self._args == other._args

    def __ne__(self, other):
        eq = self.__eq__(other)
        if eq is NotImplemented:
            return NotImplemented
        return not eq

    def __mro_entries__(self, bases):
        return (self._origin,)

    def __instancecheck__(self, obj):
        raise TypeError("isinstance() argument 2 cannot be a parameterized generic")

    def __subclasscheck__(self, cls):
        raise TypeError("issubclass() argument 2 cannot be a parameterized generic")

    def __reduce__(self):
        if self._starred:
            return next, (iter(GenericAlias(self._origin, self._args)),)
        return type(self), (self._origin, self._args)

    def __dir__(self):
        result = dir(self._origin)
        for name in _attr_exceptions:
            if name not in result:
                result.append(name)
        return result

    def __iter__(self):
        starred = GenericAlias(self._origin, self._args)
        object.__setattr__(starred, "_starred", True)
        yield starred

    def __or__(self, other):
        return _union_type_or(self, other)

    def __ror__(self, other):
        return _union_type_or(other, self)


# ---- Union (Objects/unionobject.c) ----

# `typing.TypeAliasType` (`_PyTypeAlias_Type`): `_typing` sets it.
_TypeAliasType = None


def _is_unionable(obj):
    return (obj is None or isinstance(obj, (type, GenericAlias, Union))
            or (_TypeAliasType is not None and type(obj) is _TypeAliasType))


def _union_type_check(arg, msg):
    if arg is None:
        return type(None)
    if _is_unionable(arg):
        return arg
    import typing
    return typing._type_check(arg, msg)


class _UnionBuilder:
    def __init__(self, is_checked):
        self.args = []
        self.hashable_args = set()
        self.unhashable_args = None
        self.is_checked = is_checked

    def add_single_unchecked(self, arg):
        try:
            hash(arg)
        except Exception:
            if self.unhashable_args is None:
                self.unhashable_args = []
            elif arg in self.unhashable_args:
                return
            self.unhashable_args.append(arg)
        else:
            if arg in self.hashable_args:
                return
            self.hashable_args.add(arg)
        self.args.append(arg)

    def add_single(self, arg):
        if arg is None:
            arg = type(None)
        elif isinstance(arg, Union):
            self.add_tuple(arg._args)
            return
        if self.is_checked:
            self.add_single_unchecked(_union_type_check(arg, "Union[arg, ...]: each arg must be a type."))
        else:
            self.add_single_unchecked(arg)

    def add_tuple(self, args):
        for arg in args:
            self.add_single(arg)

    def make(self):
        n = len(self.args)
        if n == 0:
            raise TypeError("Cannot take a Union of no types.")
        if n == 1:
            return self.args[0]
        result = object.__new__(Union)
        object.__setattr__(result, "_args", tuple(self.args))
        object.__setattr__(result, "_hashable_args", frozenset(self.hashable_args))
        object.__setattr__(result, "_unhashable_args",
                           None if self.unhashable_args is None else tuple(self.unhashable_args))
        object.__setattr__(result, "_parameters", None)
        return result


def _union_type_or(self, other):
    """`_Py_union_type_or`: `self | other` for types (`type.__or__`)."""
    if not _is_unionable(self) or not _is_unionable(other):
        return NotImplemented
    ub = _UnionBuilder(False)
    ub.add_single(self)
    ub.add_single(other)
    return ub.make()


def _union_from_tuple(args):
    """`_Py_union_from_tuple`: `Union[args]`."""
    ub = _UnionBuilder(True)
    if type(args) is tuple:
        ub.add_tuple(args)
    else:
        ub.add_single(args)
    return ub.make()


class Union:
    """Represent a union type

E.g. for int | str"""

    __module__ = "typing"

    def __new__(cls, *args, **kwargs):
        raise TypeError("cannot create 'typing.Union' instances")

    def __init_subclass__(cls, *args, **kwargs):
        raise TypeError("type 'typing.Union' is not an acceptable base type")

    @property
    def __args__(self):
        return self._args

    @property
    def __name__(self):
        """Name of the type"""
        return "Union"

    # (`__qualname__` of the object: in the class body it would be the
    # class's own; an object's attribute no class has comes here.)
    def __getattr__(self, name):
        if name == "__qualname__":
            return "Union"
        raise AttributeError("'typing.Union' object has no attribute '%s'" % name)

    @property
    def __origin__(self):
        """Always returns the type"""
        return Union

    @property
    def __parameters__(self):
        """Type variables in the types.UnionType."""
        if self._parameters is None:
            object.__setattr__(self, "_parameters", _make_parameters(self._args))
        return self._parameters

    def __hash__(self):
        if self._unhashable_args is not None:
            for arg in self._unhashable_args:
                hash(arg)
            raise TypeError("union contains %d unhashable elements" % len(self._unhashable_args))
        return hash(self._hashable_args)

    def _equal(self, other):
        if not (self._hashable_args == other._hashable_args):
            return False
        a, b = self._unhashable_args, other._unhashable_args
        if a is not None and b is not None:
            if len(a) != len(b):
                return False
            for x in a:
                if x not in b:
                    return False
            for x in b:
                if x not in a:
                    return False
        elif a is not None or b is not None:
            return False
        return True

    def __eq__(self, other):
        if not isinstance(other, Union):
            return NotImplemented
        return self._equal(other)

    def __ne__(self, other):
        if not isinstance(other, Union):
            return NotImplemented
        return not self._equal(other)

    def __repr__(self):
        return " | ".join([_type_repr(p) for p in self._args])

    def __getitem__(self, item):
        if self._parameters is None:
            object.__setattr__(self, "_parameters", _make_parameters(self._args))
        newargs = _subs_parameters(self, self._args, self._parameters, item)
        return _union_from_tuple(newargs)

    # With a union on either side, the other side is checked as
    # `Union[...]` checks it (gh-140348: `Union[int, str] | "float"`).
    def __or__(self, other):
        return _union_from_tuple((self, other))

    def __ror__(self, other):
        return _union_from_tuple((other, self))

    # (A mapping in the C, not a sequence: `__getitem__` does not make it
    # iterable.)
    __iter__ = None

    def __mro_entries__(self, bases):
        raise TypeError("Cannot subclass %r" % (self,))

    def __class_getitem__(cls, args):
        """See PEP 585"""
        return _union_from_tuple(args)

    # `isinstance(x, int | str)` / `issubclass(c, int | str)`: CPython's
    # isinstance itself checks against the union's arguments
    # (Objects/abstract.c).
    def __instancecheck__(self, obj):
        return isinstance(obj, self._args)

    def __subclasscheck__(self, cls):
        return issubclass(cls, self._args)


UnionType = Union
