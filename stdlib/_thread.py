"""_thread: low-level threading primitives.

The thin layer under `threading`: `get_ident()`, `allocate_lock()`,
`RLock`, `start_new_thread()` and `error`, built on Zython's native
threads.
"""

__zy_c_module__ = True

import threading

__all__ = ["get_ident", "allocate_lock", "RLock", "start_new_thread",
           "error", "TIMEOUT_MAX"]

error = RuntimeError
TIMEOUT_MAX = 9223372036.0


def get_ident():
    """Return a non-zero integer that uniquely identifies the current thread."""
    return threading.get_ident()


def allocate_lock():
    """Create a new lock object (unlocked)."""
    return threading.Lock()


def RLock():
    """Create a new reentrant lock object."""
    return threading.RLock()


def start_new_thread(function, args, kwargs=None):
    """Start a new thread running function(*args, **kwargs); return its id."""
    if kwargs is None:
        kwargs = {}
    t = threading.Thread(target=function, args=args, kwargs=kwargs)
    t.start()
    return t.ident
