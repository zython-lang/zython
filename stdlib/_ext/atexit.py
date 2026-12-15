"""atexit: functions to run when the program ends (the rest is native).

The functions run last first, once, when the program ends: at its end, at
`sys.exit()`, or after the traceback of an exception nobody caught.
"""

from atexit import _zy_set_runner

_exithandlers = []


def register(func, *args, **kwargs):
    """Register `func` to be called with `args` and `kwargs` at exit;
    returns `func`, so it can be a decorator."""
    if not callable(func):
        raise TypeError("the first argument must be callable")
    _exithandlers.append((func, args, kwargs))
    return func


def unregister(func):
    """Remove every registration of `func`."""
    _exithandlers[:] = [h for h in _exithandlers if h[0] != func]


def _clear():
    del _exithandlers[:]


def _ncallbacks():
    return len(_exithandlers)


def _run_exitfuncs():
    """Call the registered functions, last first; an exception one raises
    is reported and the others still run."""
    while _exithandlers:
        func, args, kwargs = _exithandlers.pop()
        try:
            func(*args, **kwargs)
        except SystemExit:
            pass
        except BaseException as e:
            import sys
            import traceback
            print("Exception ignored in atexit callback " + repr(func) + ":", file=sys.stderr)
            traceback.print_exception(e)


_zy_set_runner(_run_exitfuncs)
