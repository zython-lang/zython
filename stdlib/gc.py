"""gc: interface to the garbage collector.

`collect()` runs Zython's collector now (the `__del__` of the objects it
finds unreachable are called) and returns how many such objects it found;
`enable()`/`disable()`/`isenabled()` track the flag.
"""

__all__ = ["enable", "disable", "isenabled", "collect", "get_count",
           "get_threshold", "set_threshold", "get_objects", "get_referrers",
           "get_referents", "is_tracked", "is_finalized", "freeze",
           "unfreeze", "get_freeze_count", "garbage", "callbacks",
           "DEBUG_STATS", "DEBUG_COLLECTABLE", "DEBUG_UNCOLLECTABLE",
           "DEBUG_SAVEALL", "DEBUG_LEAK", "get_debug", "set_debug", "get_stats"]

DEBUG_STATS = 1
DEBUG_COLLECTABLE = 2
DEBUG_UNCOLLECTABLE = 4
DEBUG_SAVEALL = 32
DEBUG_LEAK = 38

garbage = []
callbacks = []
_enabled = [True]
_debug = [0]
_threshold = [2000, 10, 0]


def enable():
    """Enable automatic garbage collection."""
    _enabled[0] = True


def disable():
    """Disable automatic garbage collection."""
    _enabled[0] = False


def isenabled():
    """Returns true if automatic garbage collection is enabled."""
    return _enabled[0]


def collect(generation=2):
    """Run the garbage collector; returns the number of unreachable objects."""
    if generation < 0 or generation > 2:
        raise ValueError("invalid generation")
    return __zy_sys___zy_gc_collect()


def get_count():
    """Return a three-tuple of the current collection counts."""
    return (0, 0, 0)


def get_threshold():
    """Return the current collection thresholds."""
    return (_threshold[0], _threshold[1], _threshold[2])


def set_threshold(threshold0, threshold1=None, threshold2=None):
    """Set the collection thresholds."""
    _threshold[0] = threshold0
    if threshold1 is not None:
        _threshold[1] = threshold1
    if threshold2 is not None:
        _threshold[2] = threshold2


def get_debug():
    """Get the garbage collection debugging flags."""
    return _debug[0]


def set_debug(flags):
    """Set the garbage collection debugging flags."""
    _debug[0] = flags


def get_objects(generation=None):
    """Return a list of objects tracked by the collector."""
    return []


def get_referrers(*objs):
    """Return the list of objects that directly refer to any of objs."""
    return []


def get_referents(*objs):
    """Return the list of objects that are directly referred to by objs."""
    return []


def is_tracked(obj):
    """Returns true if the object is tracked by the garbage collector."""
    return False


def is_finalized(obj):
    """Returns true if the object has been already finalized by the GC."""
    return False


def freeze():
    """Freeze all current tracked objects."""
    pass


def unfreeze():
    """Unfreeze all objects in the permanent generation."""
    pass


def get_freeze_count():
    """Return the number of objects in the permanent generation."""
    return 0


def get_stats():
    """Return a list of dictionaries containing per-generation statistics."""
    return [{"collections": 0, "collected": 0, "uncollectable": 0}
            for _ in range(3)]
