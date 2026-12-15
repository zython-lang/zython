"""ExceptionGroup: several exceptions raised together (PEP 654).

The compiler imports this module when a program uses `ExceptionGroup` or
`except*`, and lowers each `try`/`except*` into ordinary `try`/`except` code
over the group's `exceptions`.
"""


def _matcher(condition):
    # A class, a tuple of classes, or a predicate over each exception.
    if isinstance(condition, tuple):
        return lambda e: isinstance(e, condition)
    try:
        if issubclass(condition, BaseException):
            return lambda e: isinstance(e, condition)
    except TypeError:
        pass
    if callable(condition):
        return condition
    raise TypeError("expected a function, exception type or tuple of exception types")


class BaseExceptionGroup(BaseException):
    """`BaseExceptionGroup(message, exceptions)`."""

    def __init__(self, message, exceptions):
        super().__init__(message)
        if not isinstance(message, str):
            raise TypeError("argument 1 must be str, not " + type(message).__name__)
        if len(exceptions) == 0:
            raise ValueError("second argument (exceptions) must be a non-empty sequence")
        self.message = message
        self.exceptions = tuple(exceptions)

    def __str__(self):
        n = len(self.exceptions)
        return self.message + " (" + str(n) + " sub-exception" + ("" if n == 1 else "s") + ")"

    def __repr__(self):
        return type(self).__name__ + "(" + repr(self.message) + ", " + repr(list(self.exceptions)) + ")"

    def derive(self, excs):
        """A group of the same kind and message over `excs`."""
        return type(self)(self.message, excs)

    def _split(self, match):
        if match(self):
            return self, None
        yes = []
        no = []
        for e in self.exceptions:
            if isinstance(e, BaseExceptionGroup):
                m, r = e._split(match)
                if m is not None:
                    yes.append(m)
                if r is not None:
                    no.append(r)
            elif match(e):
                yes.append(e)
            else:
                no.append(e)
        m = self.derive(yes) if yes else None
        r = self.derive(no) if no else None
        return m, r

    def split(self, condition):
        """(the group of what matches `condition`, the group of the rest);
        None for an empty side."""
        return self._split(_matcher(condition))

    def subgroup(self, condition):
        """The group of what matches `condition`, or None."""
        return self._split(_matcher(condition))[0]


class ExceptionGroup(BaseExceptionGroup, Exception):
    """`ExceptionGroup(message, exceptions)`: of `Exception`s only."""

    def __init__(self, message, exceptions):
        super().__init__(message, exceptions)
        for e in self.exceptions:
            if not isinstance(e, Exception):
                raise TypeError("Cannot nest BaseExceptions in an ExceptionGroup")
