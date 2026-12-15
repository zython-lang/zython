"""contextlib: helpers for `with` statements.

`with f(...) as x:` over a `@contextmanager` generator runs the generator's
code around the block exactly as CPython does: the part before `yield` on
entry, the rest on exit, and an exception raised in the block reaches the
`try`/`except`/`finally` that surrounds the `yield`. `suppress`, `closing`
and `nullcontext` are handled the same way, at compile time. The other
managers (`ExitStack`, `redirect_stdout`, `chdir`, ...) are ordinary classes.
"""

import os
import sys


class _GeneratorContextManager:
    """What a `@contextmanager` function returns when it is not the manager
    of a `with` written around its call (`stack.enter_context(f())`, a
    manager kept in a variable): CPython's protocol over the generator."""

    def __init__(self, func, args, kwds):
        self.gen = func(*args, **kwds)

    def __enter__(self):
        try:
            return next(self.gen)
        except StopIteration:
            raise RuntimeError("generator didn't yield") from None

    def __exit__(self, typ, value, traceback):
        if typ is None:
            try:
                next(self.gen)
            except StopIteration:
                return False
            try:
                raise RuntimeError("generator didn't stop")
            finally:
                self.gen.close()
        try:
            self.gen.throw(value)
        except StopIteration as exc:
            return exc is not value
        except BaseException as exc:
            if exc is not value:
                raise
            return False
        try:
            raise RuntimeError("generator didn't stop after throw()")
        finally:
            self.gen.close()


def contextmanager(func):
    # (`with f(...):` around the call itself runs the generator's code in
    # place, at compile time; anything else gets this manager.)
    def helper(*args, **kwds):
        return _GeneratorContextManager(func, args, kwds)
    return helper


class suppress:
    """`with suppress(E): ...` ignores the exceptions `E`."""

    def __init__(self, *exceptions):
        self.n = len(exceptions)

    def __enter__(self):
        return None

    def __exit__(self, et, ev, tb):
        return False


class nullcontext:
    """A context manager that does nothing (`with nullcontext(v) as x`)."""

    def __init__(self, enter_result=None):
        self.enter_result = enter_result

    def __enter__(self):
        return self.enter_result

    def __exit__(self, et, ev, tb):
        return False


class closing:
    """`with closing(x) as y:` calls `x.close()` at the end."""

    def __init__(self, thing):
        self.thing = thing

    def __enter__(self):
        return self.thing

    def __exit__(self, et, ev, tb):
        self.thing.close()
        return False


class AbstractContextManager:
    """Base class for context managers: `__enter__` returns `self`."""

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        return None


class AbstractAsyncContextManager:
    """Base class for asynchronous context managers."""

    async def __aenter__(self):
        return self

    async def __aexit__(self, exc_type, exc_value, traceback):
        return None


class ContextDecorator:
    """A base class that lets a context manager also be used as a decorator:
    the decorated function runs inside `with self:`."""

    def _recreate_cm(self):
        return self

    def __call__(self, func):
        def inner(*args, **kwds):
            with self._recreate_cm():
                return func(*args, **kwds)
        return inner


class redirect_stdout(AbstractContextManager):
    """`with redirect_stdout(f):` sends `sys.stdout` to `f` inside the block."""

    def __init__(self, new_target):
        self._new_target = new_target
        self._old_target = sys.stdout

    def __enter__(self):
        self._old_target = sys.stdout
        sys.stdout = self._new_target
        return self._new_target

    def __exit__(self, exctype, excinst, exctb):
        sys.stdout = self._old_target
        return None


class redirect_stderr(AbstractContextManager):
    """`with redirect_stderr(f):` sends `sys.stderr` to `f` inside the block."""

    def __init__(self, new_target):
        self._new_target = new_target
        self._old_target = sys.stderr

    def __enter__(self):
        self._old_target = sys.stderr
        sys.stderr = self._new_target
        return self._new_target

    def __exit__(self, exctype, excinst, exctb):
        sys.stderr = self._old_target
        return None


class chdir(AbstractContextManager):
    """`with chdir(path):` changes the working directory for the block and
    restores the previous one afterwards."""

    def __init__(self, path):
        self.path = path
        self._old_cwd = []

    def __enter__(self):
        self._old_cwd.append(os.getcwd())
        os.chdir(self.path)

    def __exit__(self, exc_type, exc_value, traceback):
        os.chdir(self._old_cwd.pop())


# The entries of an `ExitStack`: what to run at exit and how.
_CM = 0        # an object with `__exit__`
_EXIT = 1      # an `__exit__`-style callable
_CALLBACK = 2  # `func(*args, **kwds)`, never suppresses


class ExitStack(AbstractContextManager):
    """A context manager that unwinds a dynamic set of context managers and
    callbacks, last in first out, when the block ends."""

    def __init__(self):
        self._exit_callbacks = []

    def pop_all(self):
        """Move every pending callback to a new `ExitStack` and return it."""
        new_stack = ExitStack()
        new_stack._exit_callbacks = self._exit_callbacks
        self._exit_callbacks = []
        return new_stack

    def push(self, exit):
        """Register an object with `__exit__`, or an `__exit__`-style
        callable taking `(exc_type, exc, tb)`. Returns `exit`."""
        if hasattr(exit, "__exit__"):
            self._exit_callbacks.append((_CM, exit, (), {}))
        else:
            self._exit_callbacks.append((_EXIT, exit, (), {}))
        return exit

    def enter_context(self, cm):
        """Enter `cm` and register its `__exit__`; returns what
        `__enter__` returned."""
        if not hasattr(cm, "__enter__") or not hasattr(cm, "__exit__"):
            name = type(cm).__module__ + "." + type(cm).__qualname__
            raise TypeError("'" + name + "' object does not support the context manager protocol")
        result = cm.__enter__()
        self._exit_callbacks.append((_CM, cm, (), {}))
        return result

    def callback(self, func, /, *args, **kwds):
        """Register `func(*args, **kwds)` to run at exit. Returns `func`."""
        self._exit_callbacks.append((_CALLBACK, func, args, kwds))
        return func

    def close(self):
        """Unwind the stack now."""
        self.__exit__(None, None, None)

    def __exit__(self, exc_type, exc_value, traceback):
        received = exc_value is not None
        pending = exc_value
        tb = traceback
        raised = False
        suppressed = False
        while self._exit_callbacks:
            kind, target, args, kwds = self._exit_callbacks.pop()
            try:
                et = None
                if pending is not None:
                    et = type(pending)
                if kind == _CM:
                    # (The exception stands for its type too, as a `with`
                    # statement passes it.)
                    done = target.__exit__(pending, pending, None)
                elif kind == _EXIT:
                    done = target(et, pending, tb)
                else:
                    target(*args, **kwds)
                    done = False
                if done:
                    suppressed = True
                    raised = False
                    pending = None
                    tb = None
            except BaseException as new_exc:
                raised = True
                pending = new_exc
                tb = None
        if raised:
            raise pending
        return received and suppressed


class aclosing(AbstractAsyncContextManager):
    """`async with aclosing(x) as y:` awaits `x.aclose()` at the end."""

    def __init__(self, thing):
        self.thing = thing

    async def __aenter__(self):
        return self.thing

    async def __aexit__(self, *exc_info):
        await self.thing.aclose()
