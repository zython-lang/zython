"""Primitives and accelerators for the typing module.

CPython's C module `_typing` (Modules/_typingmodule.c), with the types of
Objects/typevarobject.c (`TypeVar`, `ParamSpec`, `ParamSpecArgs`,
`ParamSpecKwargs`, `TypeVarTuple`, `TypeAliasType`, `Generic`,
`NoDefault`) written in Python with the behaviour of that C (CPython
3.14). `Union` is `types.UnionType` (Objects/unionobject.c, in `_types`).
As in the C, what typing.py implements (`_type_check`, the substitutions,
`Generic`'s subscription and subclassing) is called there, in typing.py.
"""

import sys
import _types
from _types import Union, GenericAlias, _make_parameters

# annotationlib.Format.STRING (`_Py_ANNOTATE_FORMAT_STRING`).
_FORMAT_STRING = 4


# A built-in function in the C: a class attribute (`NewType.__call__`)
# that holds it is not bound to the object.
@staticmethod
def _idfunc(x, /):
    return x


# (`call_typing_func_object`: the C calls the function `name` of typing.py,
# imported then; here each place calls it so.)


def _type_check(arg, msg):
    # Calling typing.py here leads to bootstrapping problems
    if arg is None:
        return type(None)
    import typing
    return typing._type_check(arg, msg)


def _make_union(self, other):
    """`make_union`: `self | other` for a TypeVar or a ParamSpec, a
    typing.Union (which, unlike `int | str`, takes forward references)."""
    return _types._union_from_tuple((self, other))


def _caller():
    """`caller`: the module of the function that called the constructor."""
    return sys._getframemodulename(2)


def _unpack(self):
    import typing
    return typing.Unpack[self]


def _unpack_typevartuples(params):
    # TypeVarTuple must be unpacked when passed to Generic, so we do that here.
    if any(type(param) is TypeVarTuple for param in params):
        return tuple([_unpack(param) if type(param) is TypeVarTuple else param for param in params])
    return params


def _not_a_base(cls, name):
    raise TypeError("type '%s' is not an acceptable base type" % name)


class NoDefaultType:
    """The type of the NoDefault singleton."""

    __module__ = "builtins"
    __slots__ = ()

    def __new__(cls, *args, **kwargs):
        if args or kwargs:
            raise TypeError("NoDefaultType takes no arguments")
        return NoDefault

    def __init_subclass__(cls, *args, **kwargs):
        _not_a_base(cls, "NoDefaultType")

    def __repr__(self):
        return "typing.NoDefault"

    def __reduce__(self):
        return "NoDefault"


NoDefault = object.__new__(NoDefaultType)


class _ConstEvaluator:
    """Internal type for implementing evaluation functions."""

    __module__ = "_typing"

    def __new__(cls, *args, **kwargs):
        raise TypeError("cannot create '_typing._ConstEvaluator' instances")

    def __init_subclass__(cls, *args, **kwargs):
        _not_a_base(cls, "_typing._ConstEvaluator")

    def __repr__(self):
        return "<constevaluator %r>" % (self._value,)

    def __call__(self, format, /):
        value = self._value
        if format == _FORMAT_STRING:
            if isinstance(value, tuple):
                return "(" + ", ".join([_types._type_repr(item) for item in value]) + ")"
            return _types._type_repr(value)
        return value


def _constevaluator(value):
    """`constevaluator_alloc`."""
    ce = object.__new__(_ConstEvaluator)
    ce._value = value
    return ce


def _has_default(self):
    return (self._evaluate_default is not None
            or (self._default_value is not NoDefault and self._default_value is not _UNSET))


# A field the C leaves NULL.
_UNSET = object()


def _default(self):
    if self._default_value is not _UNSET:
        return self._default_value
    if self._evaluate_default is None:
        return NoDefault
    self._default_value = self._evaluate_default()
    return self._default_value


def _evaluate_default(self):
    if self._evaluate_default is not None:
        return self._evaluate_default
    if self._default_value is not _UNSET:
        return _constevaluator(self._default_value)
    return None


def _readonly(name):
    def get(self):
        return getattr(self, name)
    return property(get)


class TypeVar:
    """Type variable.

The preferred way to construct a type variable is via the dedicated
syntax for generic functions, classes, and type aliases::

    class Sequence[T]:  # T is a TypeVar
        ...

This syntax can also be used to create bound and constrained type
variables::

    # S is a TypeVar bound to str
    class StrSequence[S: str]:
        ...

    # A is a TypeVar constrained to str or bytes
    class StrOrBytesSequence[A: (str, bytes)]:
        ...

Type variables can also have defaults:

    class IntDefault[T = int]:
        ...

However, if desired, reusable type variables can also be constructed
manually, like so::

   T = TypeVar('T')  # Can be anything
   S = TypeVar('S', bound=str)  # Can be any subtype of str
   A = TypeVar('A', str, bytes)  # Must be exactly str or bytes
   D = TypeVar('D', default=int)  # Defaults to int

Type variables exist primarily for the benefit of static type
checkers.  They serve as the parameters for generic types as well
as for generic function and type alias definitions.

The variance of type variables is inferred by type checkers when they
are created through the type parameter syntax and when
``infer_variance=True`` is passed. Manually created type variables may
be explicitly marked covariant or contravariant by passing
``covariant=True`` or ``contravariant=True``. By default, manually
created type variables are invariant. See PEP 484 and PEP 695 for more
details.
"""

    __module__ = "typing"

    def __new__(cls, name, *constraints, bound=None, default=NoDefault,
                covariant=False, contravariant=False, infer_variance=False):
        if not isinstance(name, str):
            raise TypeError("typevar() argument 'name' must be str, not %s" % _types._fully_qualified_name(type(name)))
        covariant = bool(covariant)
        contravariant = bool(contravariant)
        infer_variance = bool(infer_variance)
        if covariant and contravariant:
            raise ValueError("Bivariant types are not supported.")
        if infer_variance and (covariant or contravariant):
            raise ValueError("Variance cannot be specified with infer_variance.")
        if bound is None:
            bound = _UNSET
        if bound is not _UNSET:
            bound = _type_check(bound, "Bound must be a type.")
        if len(constraints) == 1:
            raise TypeError("A single constraint is not allowed")
        elif len(constraints) == 0:
            constraints = _UNSET
        elif bound is not _UNSET:
            raise TypeError("Constraints cannot be combined with bound=...")
        return _typevar_alloc(name, bound, None, constraints, None, default,
                              covariant, contravariant, infer_variance, _caller())

    def __init_subclass__(cls, *args, **kwargs):
        _not_a_base(cls, "typing.TypeVar")

    __name__ = _readonly("_name")
    __covariant__ = _readonly("_covariant")
    __contravariant__ = _readonly("_contravariant")
    __infer_variance__ = _readonly("_infer_variance")

    @property
    def __bound__(self):
        if self._bound is not _UNSET:
            return self._bound
        if self._evaluate_bound is None:
            return None
        self._bound = self._evaluate_bound()
        return self._bound

    @property
    def __constraints__(self):
        if self._constraints is not _UNSET:
            return self._constraints
        if self._evaluate_constraints is None:
            return ()
        self._constraints = self._evaluate_constraints()
        return self._constraints

    @property
    def __default__(self):
        return _default(self)

    @property
    def evaluate_bound(self):
        if self._evaluate_bound is not None:
            return self._evaluate_bound
        if self._bound is not _UNSET:
            return _constevaluator(self._bound)
        return None

    @property
    def evaluate_constraints(self):
        if self._evaluate_constraints is not None:
            return self._evaluate_constraints
        if self._constraints is not _UNSET:
            return _constevaluator(self._constraints)
        return None

    @property
    def evaluate_default(self):
        return _evaluate_default(self)

    def __repr__(self):
        if self._infer_variance:
            return self._name
        variance = "+" if self._covariant else "-" if self._contravariant else "~"
        return variance + self._name

    def __or__(self, right):
        return _make_union(self, right)

    def __ror__(self, left):
        return _make_union(left, self)

    def __typing_subst__(self, arg, /):
        import typing
        return typing._typevar_subst(self, arg)

    def __typing_prepare_subst__(self, alias, args, /):
        params = alias.__parameters__
        i = params.index(self)
        if i < len(args):
            # We already have a value for our TypeVar
            return args
        elif i == len(args):
            # If the TypeVar has a default, use it.
            dflt = _default(self)
            if dflt is not NoDefault:
                return tuple(args) + (dflt,)
        raise TypeError("Too few arguments for %s; actual %d, expected at least %d"
                        % (alias, len(args), i + 1))

    def __reduce__(self):
        return self._name

    def has_default(self):
        return _has_default(self)

    def __mro_entries__(self, bases, /):
        raise TypeError("Cannot subclass an instance of TypeVar")


def _typevar_alloc(name, bound, evaluate_bound, constraints, evaluate_constraints,
                   default_value, covariant, contravariant, infer_variance, module):
    tv = object.__new__(TypeVar)
    tv._name = name
    tv._bound = bound
    tv._evaluate_bound = evaluate_bound
    tv._constraints = constraints
    tv._evaluate_constraints = evaluate_constraints
    tv._default_value = default_value
    tv._evaluate_default = None
    tv._covariant = covariant
    tv._contravariant = contravariant
    tv._infer_variance = infer_variance
    if module is not _UNSET:
        tv.__module__ = module
    return tv


class ParamSpecArgs:
    """The args for a ParamSpec object.

Given a ParamSpec object P, P.args is an instance of ParamSpecArgs.

ParamSpecArgs objects have a reference back to their ParamSpec::

    >>> P = ParamSpec("P")
    >>> P.args.__origin__ is P
    True

This type is meant for runtime introspection and has no special meaning
to static type checkers.
"""

    __module__ = "typing"

    def __new__(cls, origin):
        psa = object.__new__(cls)
        psa._origin = origin
        return psa

    def __init_subclass__(cls, *args, **kwargs):
        _not_a_base(cls, "typing.ParamSpecArgs")

    @property
    def __origin__(self):
        return self._origin

    def __eq__(self, other):
        if type(self) is not type(other):
            return NotImplemented
        return self._origin == other._origin

    def __ne__(self, other):
        if type(self) is not type(other):
            return NotImplemented
        return self._origin != other._origin

    __hash__ = None

    def __repr__(self):
        if type(self._origin) is ParamSpec:
            return "%s.args" % self._origin._name
        return "%r.args" % (self._origin,)

    def __mro_entries__(self, bases, /):
        raise TypeError("Cannot subclass an instance of ParamSpecArgs")


class ParamSpecKwargs:
    """The kwargs for a ParamSpec object.

Given a ParamSpec object P, P.kwargs is an instance of ParamSpecKwargs.

ParamSpecKwargs objects have a reference back to their ParamSpec::

    >>> P = ParamSpec("P")
    >>> P.kwargs.__origin__ is P
    True

This type is meant for runtime introspection and has no special meaning
to static type checkers.
"""

    __module__ = "typing"

    def __new__(cls, origin):
        psa = object.__new__(cls)
        psa._origin = origin
        return psa

    def __init_subclass__(cls, *args, **kwargs):
        _not_a_base(cls, "typing.ParamSpecKwargs")

    @property
    def __origin__(self):
        return self._origin

    def __eq__(self, other):
        if type(self) is not type(other):
            return NotImplemented
        return self._origin == other._origin

    def __ne__(self, other):
        if type(self) is not type(other):
            return NotImplemented
        return self._origin != other._origin

    __hash__ = None

    def __repr__(self):
        if type(self._origin) is ParamSpec:
            return "%s.kwargs" % self._origin._name
        return "%r.kwargs" % (self._origin,)

    def __mro_entries__(self, bases, /):
        raise TypeError("Cannot subclass an instance of ParamSpecKwargs")


class ParamSpec:
    """Parameter specification variable.

The preferred way to construct a parameter specification is via the
dedicated syntax for generic functions, classes, and type aliases,
where the use of '**' creates a parameter specification::

    type IntFunc[**P] = Callable[P, int]

The following syntax creates a parameter specification that defaults
to a callable accepting two positional-only arguments of types int
and str:

    type IntFuncDefault[**P = (int, str)] = Callable[P, int]

For compatibility with Python 3.11 and earlier, ParamSpec objects
can also be created as follows::

    P = ParamSpec('P')
    DefaultP = ParamSpec('DefaultP', default=(int, str))

Parameter specification variables exist primarily for the benefit of
static type checkers.  They are used to forward the parameter types of
one callable to another callable, a pattern commonly found in
higher-order functions and decorators.  They are only valid when used
in ``Concatenate``, or as the first argument to ``Callable``, or as
parameters for user-defined Generics. See class Generic for more
information on generic types.

An example for annotating a decorator::

    def add_logging[**P, T](f: Callable[P, T]) -> Callable[P, T]:
        '''A type-safe decorator to add logging to a function.'''
        def inner(*args: P.args, **kwargs: P.kwargs) -> T:
            logging.info(f'{f.__name__} was called')
            return f(*args, **kwargs)
        return inner

    @add_logging
    def add_two(x: float, y: float) -> float:
        '''Add two numbers together.'''
        return x + y

Parameter specification variables can be introspected. e.g.::

    >>> P = ParamSpec("P")
    >>> P.__name__
    'P'

Note that only parameter specification variables defined in the global
scope can be pickled.
"""

    __module__ = "typing"

    def __new__(cls, name, *, bound=None, default=NoDefault,
                covariant=False, contravariant=False, infer_variance=False):
        if not isinstance(name, str):
            raise TypeError("paramspec() argument 'name' must be str, not %s" % _types._fully_qualified_name(type(name)))
        covariant = bool(covariant)
        contravariant = bool(contravariant)
        infer_variance = bool(infer_variance)
        if covariant and contravariant:
            raise ValueError("Bivariant types are not supported.")
        if infer_variance and (covariant or contravariant):
            raise ValueError("Variance cannot be specified with infer_variance.")
        bound = _type_check(bound, "Bound must be a type.")
        return _paramspec_alloc(name, bound, default, covariant, contravariant,
                                infer_variance, _caller())

    def __init_subclass__(cls, *args, **kwargs):
        _not_a_base(cls, "typing.ParamSpec")

    __name__ = _readonly("_name")
    __bound__ = _readonly("_bound")
    __covariant__ = _readonly("_covariant")
    __contravariant__ = _readonly("_contravariant")
    __infer_variance__ = _readonly("_infer_variance")

    @property
    def args(self):
        """Represents positional arguments."""
        return ParamSpecArgs(self)

    @property
    def kwargs(self):
        """Represents keyword arguments."""
        return ParamSpecKwargs(self)

    @property
    def __default__(self):
        """The default value for this ParamSpec."""
        return _default(self)

    @property
    def evaluate_default(self):
        return _evaluate_default(self)

    def __repr__(self):
        if self._infer_variance:
            return self._name
        variance = "+" if self._covariant else "-" if self._contravariant else "~"
        return variance + self._name

    def __or__(self, right):
        return _make_union(self, right)

    def __ror__(self, left):
        return _make_union(left, self)

    def __typing_subst__(self, arg, /):
        import typing
        return typing._paramspec_subst(self, arg)

    def __typing_prepare_subst__(self, alias, args, /):
        import typing
        return typing._paramspec_prepare_subst(self, alias, args)

    def __reduce__(self):
        return self._name

    def has_default(self):
        return _has_default(self)

    def __mro_entries__(self, bases, /):
        raise TypeError("Cannot subclass an instance of ParamSpec")


def _paramspec_alloc(name, bound, default_value, covariant, contravariant,
                     infer_variance, module):
    ps = object.__new__(ParamSpec)
    ps._name = name
    ps._bound = bound
    ps._covariant = covariant
    ps._contravariant = contravariant
    ps._infer_variance = infer_variance
    ps._default_value = default_value
    ps._evaluate_default = None
    if module is not _UNSET:
        ps.__module__ = module
    return ps


class TypeVarTuple:
    """Type variable tuple. A specialized form of type variable that enables
variadic generics.

The preferred way to construct a type variable tuple is via the
dedicated syntax for generic functions, classes, and type aliases,
where a single '*' indicates a type variable tuple::

    def move_first_element_to_last[T, *Ts](tup: tuple[T, *Ts]) -> tuple[*Ts, T]:
        return (*tup[1:], tup[0])

Type variables tuples can have default values:

    type AliasWithDefault[*Ts = (str, int)] = tuple[*Ts]

For compatibility with Python 3.11 and earlier, TypeVarTuple objects
can also be created as follows::

    Ts = TypeVarTuple('Ts')  # Can be given any name
    DefaultTs = TypeVarTuple('Ts', default=(str, int))

Just as a TypeVar (type variable) is a placeholder for a single type,
a TypeVarTuple is a placeholder for an *arbitrary* number of types. For
example, if we define a generic class using a TypeVarTuple::

    class C[*Ts]: ...

Then we can parameterize that class with an arbitrary number of type
arguments::

    C[int]       # Fine
    C[int, str]  # Also fine
    C[()]        # Even this is fine

For more details, see PEP 646.

Note that only TypeVarTuples defined in the global scope can be
pickled.
"""

    __module__ = "typing"

    def __new__(cls, name, *, default=NoDefault):
        if not isinstance(name, str):
            raise TypeError("typevartuple() argument 'name' must be str, not %s" % _types._fully_qualified_name(type(name)))
        return _typevartuple_alloc(name, _caller(), default)

    def __init_subclass__(cls, *args, **kwargs):
        _not_a_base(cls, "typing.TypeVarTuple")

    __name__ = _readonly("_name")

    @property
    def __default__(self):
        """The default value for this TypeVarTuple."""
        return _default(self)

    @property
    def evaluate_default(self):
        return _evaluate_default(self)

    def __iter__(self):
        yield _unpack(self)

    def __repr__(self):
        return self._name

    def __typing_subst__(self, arg, /):
        raise TypeError("Substitution of bare TypeVarTuple is not supported")

    def __typing_prepare_subst__(self, alias, args, /):
        import typing
        return typing._typevartuple_prepare_subst(self, alias, args)

    def __reduce__(self):
        return self._name

    def has_default(self):
        return _has_default(self)

    def __mro_entries__(self, bases, /):
        raise TypeError("Cannot subclass an instance of TypeVarTuple")


def _typevartuple_alloc(name, module, default_value):
    tvt = object.__new__(TypeVarTuple)
    tvt._name = name
    tvt._default_value = default_value
    tvt._evaluate_default = None
    if module is not _UNSET:
        tvt.__module__ = module
    return tvt


def _type_param_default(typeparam):
    """`get_type_param_default`."""
    if type(typeparam) in (TypeVar, ParamSpec, TypeVarTuple):
        return _default(typeparam)
    raise TypeError("Expected a type param, got %r" % (typeparam,))


class TypeAliasType:
    """Type alias.

Type aliases are created through the type statement::

    type Alias = int

In this example, Alias and int will be treated equivalently by static
type checkers.

At runtime, Alias is an instance of TypeAliasType. The __name__
attribute holds the name of the type alias. The value of the type alias
is stored in the __value__ attribute. It is evaluated lazily, so the
value is computed only if the attribute is accessed.

Type aliases can also be generic::

    type ListOrSet[T] = list[T] | set[T]

In this case, the type parameters of the alias are stored in the
__type_params__ attribute.

See PEP 695 for more information.
"""

    __module__ = "typing"

    def __new__(cls, name, value, *, type_params=_UNSET):
        if not isinstance(name, str):
            raise TypeError("typealias() argument 'name' must be str, not %s" % _types._fully_qualified_name(type(name)))
        if type_params is not _UNSET and not isinstance(type_params, tuple):
            raise TypeError("type_params must be a tuple")
        checked_params = _typealias_check_type_params(type_params)
        return _typealias_alloc(name, checked_params, None, value, _caller())

    def __init_subclass__(cls, *args, **kwargs):
        _not_a_base(cls, "typing.TypeAliasType")

    __name__ = _readonly("_name")

    @property
    def __value__(self):
        if self._value is not _UNSET:
            return self._value
        self._value = self._compute_value()
        return self._value

    @property
    def evaluate_value(self):
        if self._compute_value is not None:
            return self._compute_value
        return _constevaluator(self._value)

    @property
    def __parameters__(self):
        if self._type_params is _UNSET:
            return ()
        return _unpack_typevartuples(self._type_params)

    @property
    def __type_params__(self):
        if self._type_params is _UNSET:
            return ()
        return self._type_params

    def __repr__(self):
        return self._name

    def __reduce__(self):
        return self._name

    def __getitem__(self, args):
        if self._type_params is _UNSET:
            raise TypeError("Only generic type aliases are subscriptable")
        return GenericAlias(self, args)

    def __or__(self, other):
        return _types._union_type_or(self, other)

    def __ror__(self, other):
        return _types._union_type_or(other, self)

    def __iter__(self):
        yield _unpack(self)


def _typealias_check_type_params(type_params):
    if type_params is _UNSET or not len(type_params):
        # 0-length tuples are the same as `NULL`.
        return _UNSET
    default_seen = False
    for type_param in type_params:
        dflt = _type_param_default(type_param)
        if dflt is NoDefault:
            if default_seen:
                raise TypeError("non-default type parameter '%r' follows default type parameter"
                                % (type_param,))
        else:
            default_seen = True
    return type_params


def _typealias_alloc(name, type_params, compute_value, value, module):
    ta = object.__new__(TypeAliasType)
    ta._name = name
    ta._type_params = type_params
    ta._compute_value = compute_value
    ta._value = value
    # (`typealias_module`, a getset in the C: what it gives does not change.)
    if module is _UNSET:
        module = getattr(compute_value, "__module__", None) if compute_value is not None else None
    ta.__module__ = module
    return ta


_types._TypeAliasType = TypeAliasType


class Generic:
    """Abstract base class for generic types.

On Python 3.12 and newer, generic classes implicitly inherit from
Generic when they declare a parameter list after the class's name::

    class Mapping[KT, VT]:
        def __getitem__(self, key: KT) -> VT:
            ...
        # Etc.

On older versions of Python, however, generic classes have to
explicitly inherit from Generic.

After a class has been declared to be generic, it can then be used as
follows::

    def lookup_name[KT, VT](mapping: Mapping[KT, VT], key: KT, default: VT) -> VT:
        try:
            return mapping[key]
        except KeyError:
            return default
"""

    __module__ = "typing"
    __slots__ = ()

    def __class_getitem__(cls, *args, **kwargs):
        """Parameterizes a generic class.

At least, parameterizing a generic class is the *main* thing this
method does. For example, for some generic class `Foo`, this is called
when we do `Foo[int]` - there, with `cls=Foo` and `params=int`.

However, note that this method is also called when defining generic
classes in the first place with `class Foo[T]: ...`.
"""
        import typing
        return typing._generic_class_getitem(cls, *args, **kwargs)

    def __init_subclass__(cls, *args, **kwargs):
        """Function to initialize subclasses."""
        import typing
        return typing._generic_init_subclass(cls, *args, **kwargs)
