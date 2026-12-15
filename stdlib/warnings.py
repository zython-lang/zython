"""warnings: issue warning messages and control what happens to them.

A compact implementation of the standard `warnings` API. Warnings are
written to stderr as `file: Category: message`; the filters (`ignore`,
`error`, `always`, `default`, `once`, `module`) and `catch_warnings`
(with `record=True`) behave like CPython's.
"""

import sys

filters = []
_onceregistry = {}
_filters_version = 1


class WarningMessage:
    """One recorded warning (what `catch_warnings(record=True)` collects)."""

    def __init__(self, message, category, filename, lineno, file=None,
                 line=None, source=None):
        self.message = message
        self.category = category
        self.filename = filename
        self.lineno = lineno
        self.file = file
        self.line = line
        self.source = source
        self._category_name = category.__name__ if category else None

    def __str__(self):
        return ("{message : %r, category : %r, filename : %r, lineno : %s, "
                "line : %r}" % (self.message, self._category_name,
                                self.filename, self.lineno, self.line))


def _getline(filename, lineno):
    """Line `lineno` of the file `filename` ("" if there is none)."""
    try:
        with open(filename, encoding="utf-8", errors="replace") as f:
            for i, text in enumerate(f, 1):
                if i == lineno:
                    return text
    except (OSError, ValueError):
        pass
    return ""


def formatwarning(message, category, filename, lineno, line=None):
    """Format a warning the standard way."""
    s = "%s:%s: %s: %s\n" % (filename, lineno, category.__name__, message)
    if line is None:
        line = _getline(filename, lineno)
    if line:
        s += "  %s\n" % line.strip()
    return s


def _showwarnmsg(msg):
    text = formatwarning(msg.message, msg.category, msg.filename, msg.lineno, msg.line)
    if msg.file is not None:
        msg.file.write(text)
    else:
        sys.stderr.write(text)


def showwarning(message, category, filename, lineno, file=None, line=None):
    """Hook to write a warning to a file; replace if you like."""
    _showwarnmsg(WarningMessage(message, category, filename, lineno, file, line))


_recorders = []


def _filters_mutated():
    # The registries of the modules forget what they saw (their `version`).
    global _filters_version
    _filters_version += 1


def _add_filter(action, message, category, module, lineno, append):
    _filters_mutated()
    item = (action, message, category, module, lineno)
    if item in filters:
        filters.remove(item)
    if append:
        filters.append(item)
    else:
        filters.insert(0, item)


_ACTIONS = ("error", "ignore", "always", "all", "default", "module", "once")


def filterwarnings(action, message="", category=Warning, module="", lineno=0,
                   append=False):
    """Insert an entry into the list of warnings filters (at the front)."""
    if action not in _ACTIONS:
        raise ValueError("invalid action: %r" % (action,))
    if not isinstance(lineno, int) or lineno < 0:
        raise ValueError("lineno must be an int >= 0")
    _add_filter(action, message, category, module, lineno, append)


def simplefilter(action, category=Warning, lineno=0, append=False):
    """Insert a simple entry into the list of warnings filters (at the front)."""
    if action not in _ACTIONS:
        raise ValueError("invalid action: %r" % (action,))
    if not isinstance(lineno, int) or lineno < 0:
        raise ValueError("lineno must be an int >= 0")
    _add_filter(action, "", category, "", lineno, append)


def resetwarnings():
    """Clear the list of warning filters, so that no filters are active."""
    del filters[:]
    _filters_mutated()


def _match(pattern, text):
    if not pattern:
        return True
    import re
    return re.match(pattern, text, re.I) is not None


def _action_for(text, category, module, lineno):
    for item in filters:
        action, msg, cat, mod, ln = item
        if (_match(msg, text) and issubclass(category, cat)
                and (not mod or mod == module) and (ln == 0 or ln == lineno)):
            return action
    return "default"


def warn_explicit(message, category, filename, lineno, module=None,
                  registry=None, module_globals=None, source=None):
    """Low-level interface to warnings functionality."""
    if module is None:
        module = filename or "<unknown>"
        if module[-3:].lower() == ".py":
            module = module[:-3]
    if isinstance(message, Warning):
        text = str(message)
        category = type(message)
    else:
        text = str(message)
        if category is None:
            category = UserWarning
        message = category(text)
    if registry is None:
        registry = {}
    # What the module's registry saw under other filters is forgotten.
    if registry.get("version", 0) != _filters_version:
        registry.clear()
        registry["version"] = _filters_version
    action = _action_for(text, category, module, lineno)
    if action == "ignore":
        return
    if action == "error":
        raise message
    key = (text, category, lineno)
    if action == "once":
        okey = (text, category)
        if okey in _onceregistry:
            return
        _onceregistry[okey] = 1
    elif action == "module":
        mkey = (text, category, 0)
        if mkey in registry:
            return
        registry[mkey] = 1
    elif action == "default":
        if key in registry:
            return
        registry[key] = 1
    msg = WarningMessage(message, category, filename, lineno, None, None, source)
    # (`catch_warnings()` without `record` shows them as usual.)
    if _recorders and _recorders[-1] is not None:
        _recorders[-1].append(msg)
        return
    _showwarnmsg(msg)


def warn(message, category=None, stacklevel=1, source=None, *,
         skip_file_prefixes=()):
    """Issue a warning, or maybe ignore it or raise an exception."""
    if isinstance(message, Warning):
        category = type(message)
    if category is None:
        category = UserWarning
    if not (isinstance(category, type) and issubclass(category, Warning)):
        raise TypeError("category must be a Warning subclass, not '%s'"
                        % type(category).__name__)
    # Where the warning is: the frame `stacklevel` calls up (1, the caller).
    try:
        frame = sys._getframe(stacklevel)
    except ValueError:
        globals = {"__name__": "sys"}
        filename = "<sys>"
        lineno = 0
    else:
        globals = frame.f_globals
        filename = frame.f_code.co_filename
        lineno = frame.f_lineno
    module = globals.get("__name__", "<string>")
    registry = globals.setdefault("__warningregistry__", {})
    warn_explicit(message, category, filename, lineno, module, registry,
                  globals, source)


_DEPRECATED_MSG = "{name!r} is deprecated and slated for removal in Python {remove}"


def _deprecated(name, message=_DEPRECATED_MSG, *, remove, _version=sys.version_info):
    """Warn that *name* is deprecated or should be removed (used by the stdlib)."""
    remove_formatted = "%d.%d" % (remove[0], remove[1])
    cur = (_version[0], _version[1])
    if cur > remove or (cur == remove and _version[3] != "alpha"):
        msg = "%r was slated for removal after Python %s alpha" % (name, remove_formatted)
        raise RuntimeError(msg)
    msg = message.format(name=name, remove=remove_formatted)
    warn(msg, DeprecationWarning, stacklevel=3)


class catch_warnings:
    """Guard the warnings filters, restoring them when the block exits.

    With `record=True`, `__enter__` returns a list that collects every
    warning issued inside the block (as `WarningMessage` objects).
    """

    def __init__(self, *, record=False, module=None, action=None,
                 category=Warning, lineno=0, append=False):
        self._record = record
        self._entered = False
        self._action = action
        self._category = category
        self._lineno = lineno
        self._append = append
        self._saved = []
        self._log = []

    def __repr__(self):
        args = []
        if self._record:
            args.append("record=True")
        return "%s(%s)" % (type(self).__name__, ", ".join(args))

    def __enter__(self):
        if self._entered:
            raise RuntimeError("Cannot enter %r twice" % self)
        self._entered = True
        self._saved = filters[:]
        _filters_mutated()
        if self._action:
            simplefilter(self._action, self._category, self._lineno, self._append)
        if self._record:
            self._log = []
            _recorders.append(self._log)
            return self._log
        _recorders.append(None)
        return None

    def __exit__(self, *exc_info):
        if not self._entered:
            raise RuntimeError("Cannot exit %r without entering first" % self)
        del filters[:]
        filters.extend(self._saved)
        _filters_mutated()
        if _recorders:
            _recorders.pop()
        return False


class deprecated:
    """Indicate that a class, function or overload is deprecated."""

    def __init__(self, message, /, *, category=DeprecationWarning, stacklevel=1):
        if not isinstance(message, str):
            raise TypeError(
                "Expected an object of type str for 'message', not %r"
                % (type(message).__name__,))
        self.message = message
        self.category = category
        self.stacklevel = stacklevel

    def __call__(self, arg):
        msg = self.message
        category = self.category

        def wrapper(*args, **kwargs):
            if category is not None:
                warn(msg, category)
            return arg(*args, **kwargs)

        wrapper.__deprecated__ = msg
        return wrapper


# Default filters, as CPython installs them in a release build.
filters.append(("default", "", DeprecationWarning, "__main__", 0))
filters.append(("ignore", "", DeprecationWarning, "", 0))
filters.append(("ignore", "", PendingDeprecationWarning, "", 0))
filters.append(("ignore", "", ImportWarning, "", 0))
filters.append(("ignore", "", ResourceWarning, "", 0))
