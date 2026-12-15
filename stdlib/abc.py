"""abc: abstract base classes (`class Shape(ABC)` with `@abstractmethod`).

A class with abstract methods that are not overridden cannot be
instantiated: the compiler reports the same TypeError CPython raises.
"""


class ABCMeta(type):
    """The metaclass of abstract classes (a class of `type`, as CPython's)."""

    # The counter `get_cache_token` reports (CPython's _py_abc).
    _abc_invalidation_counter = 0


class ABC:
    """Base class of an abstract class."""
    pass


def abstractmethod(funcobj):
    """Mark a method as abstract: subclasses must override it."""
    return funcobj


def abstractclassmethod(funcobj):
    return funcobj


def abstractstaticmethod(funcobj):
    return funcobj


def abstractproperty(funcobj):
    return funcobj


def get_cache_token():
    """Returns the current ABC cache token.

    The token is an opaque object (supporting equality testing) identifying the
    current version of the ABC cache for virtual subclasses. The token changes
    with every call to ``register()`` on any ABC.
    """
    return ABCMeta._abc_invalidation_counter


def update_abstractmethods(cls):
    """Recalculate the set of abstract methods of an abstract class.

    If a class has had one of its abstract methods implemented after the
    class was created, the method will not be considered implemented until
    this function is called. Alternatively, if a new abstract method has been
    added to the class, it will only be considered an abstract method of the
    class after this function is called.

    This function should be called before any use is made of the class,
    usually in class decorators that add methods to the subject class.

    Returns cls, to allow usage as a class decorator.

    If cls is not an instance of ABCMeta, does nothing.
    """
    if not hasattr(cls, '__abstractmethods__'):
        # We check for __abstractmethods__ here because cls might by a C
        # implementation or a python implementation (especially during
        # testing), and we want to handle both cases.
        return cls

    abstracts = set()
    # Check the existing abstract methods of the parents, keep only the ones
    # that are not implemented.
    for scls in cls.__bases__:
        for name in getattr(scls, '__abstractmethods__', ()):
            value = getattr(cls, name, None)
            if getattr(value, "__isabstractmethod__", False):
                abstracts.add(name)
    # Also add any other newly added abstract methods.
    for name, value in cls.__dict__.items():
        if getattr(value, "__isabstractmethod__", False):
            abstracts.add(name)
    cls.__abstractmethods__ = frozenset(abstracts)
    return cls
