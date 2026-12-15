"""traceback: print and format the tracebacks of exceptions.

The frames of an exception are the ones Zython rendered when it was raised
(`e._zy_tb`); each is printed as CPython prints it, with its source line and
the part that failed underlined (`e._zy_tb_fmt`). `e.__traceback__` stands
for those frames.
"""

import sys

__all__ = ["extract_stack", "extract_tb", "format_exception",
           "format_exception_only", "format_list", "format_stack",
           "format_tb", "print_exc", "format_exc", "print_exception",
           "print_last", "print_stack", "print_tb", "clear_frames",
           "FrameSummary", "StackSummary", "TracebackException",
           "walk_stack", "walk_tb", "print_list"]

_sentinel = object()
_src_cache = {}


def _source_line(filename, lineno):
    lines = _src_cache.get(filename)
    if lines is None:
        try:
            with open(filename) as f:
                lines = f.read().split("\n")
        except OSError:
            lines = []
        _src_cache[filename] = lines
    if 0 < lineno <= len(lines):
        return lines[lineno - 1].strip()
    return ""


class FrameSummary:
    """One frame of a traceback: where it was and the line it ran."""

    def __init__(self, filename, lineno, name, line=None):
        self.filename = filename
        self.lineno = lineno
        self.name = name
        self.line = _source_line(filename, lineno) if line is None else line

    def __repr__(self):
        return "<FrameSummary file %s, line %d in %s>" % (self.filename, self.lineno, self.name)


class StackSummary(list):
    """A list of `FrameSummary` objects."""

    @classmethod
    def from_list(cls, a_list):
        out = StackSummary()
        for item in a_list:
            out.append(item if isinstance(item, FrameSummary) else FrameSummary(item[0], item[1], item[2], item[3]))
        return out

    def format(self):
        return format_list(self)


def _limited(xs, limit):
    """`limit` entries: the first ones, or with a negative limit the last."""
    if limit is None:
        return xs
    return xs[:limit] if limit >= 0 else xs[limit:]


def _blocks(value):
    """The frames as an uncaught exception's traceback prints them (source
    line and underline included), one text per frame."""
    text = getattr(value, "_zy_tb_fmt", "")
    out = []
    for raw in text.split("\n"):
        if raw.startswith("  File "):
            out.append(raw + "\n")
        elif out and raw:
            out[-1] += raw + "\n"
    return out


def _frames_of(value):
    """The frames an exception (or its `__traceback__`) was raised through,
    outermost first."""
    out = StackSummary()
    text = getattr(value, "_zy_tb", "")
    for raw in text.split("\n"):
        s = raw.strip()
        if not s.startswith('File "'):
            continue
        q = s.find('"', 6)
        if q < 0:
            continue
        filename = s[6:q]
        rest = s[q + 1:]
        at = rest.find("line ")
        comma = rest.find(", in ")
        if at < 0 or comma < 0:
            continue
        try:
            lineno = int(rest[at + 5:comma])
        except ValueError:
            continue
        out.append(FrameSummary(filename, lineno, rest[comma + 5:]))
    return out


def format_list(extracted_list):
    """The lines that print a list of frames."""
    res = []
    for item in extracted_list:
        # (A FrameSummary, or a (filename, lineno, name, line) tuple.)
        fs = item if isinstance(item, FrameSummary) else FrameSummary(item[0], item[1], item[2], item[3])
        row = '  File "%s", line %d, in %s\n' % (fs.filename, fs.lineno, fs.name)
        line = fs.line
        if line:
            row += "    %s\n" % line
        res.append(row)
    return res


def print_list(extracted_list, file=None):
    if file is None:
        file = sys.stderr
    for item in format_list(extracted_list):
        print(item, file=file, end="")


def _type_name(value):
    t = type(value)
    name = t.__qualname__
    mod = getattr(t, "__module__", "builtins")
    if mod not in ("__main__", "builtins") and mod:
        name = mod + "." + name
    return name


def format_exception_only(exc, /, value=_sentinel, *, show_group=False, **kwargs):
    """The last line of a traceback: the exception's type and message."""
    if value is _sentinel:
        value = exc
    if value is None:
        return ["NoneType: None\n"]
    name = _type_name(value)
    msg = str(value)
    line = name + ": " + msg + "\n" if msg else name + "\n"
    out = [line]
    notes = getattr(value, "__notes__", None)
    if notes:
        for n in notes:
            out.append(str(n) + "\n")
    return out


def _format_one(value, limit, chain, seen):
    out = []
    if chain:
        cause = value.__cause__
        context = value.__context__
        if cause is not None and id(cause) not in seen:
            seen.add(id(cause))
            out.extend(_format_one(cause, limit, chain, seen))
            out.append("\nThe above exception was the direct cause of the following exception:\n\n")
        elif context is not None and not value.__suppress_context__ and id(context) not in seen:
            seen.add(id(context))
            out.extend(_format_one(context, limit, chain, seen))
            out.append("\nDuring handling of the above exception, another exception occurred:\n\n")
    blocks = _limited(_blocks(value), limit)
    if blocks:
        out.append("Traceback (most recent call last):\n")
        out.extend(blocks)
    out.extend(format_exception_only(value))
    return out


def format_exception(exc, /, value=_sentinel, tb=_sentinel, limit=None, chain=True, **kwargs):
    """The lines of the traceback `print_exception` prints."""
    if value is _sentinel:
        value = exc
    if value is None:
        return ["NoneType: None\n"]
    return _format_one(value, limit, chain, {id(value)})


def print_exception(exc, /, value=_sentinel, tb=_sentinel, limit=None, file=None, chain=True, **kwargs):
    """Print an exception and its traceback, as an uncaught one is."""
    if file is None:
        file = sys.stderr
    for line in format_exception(exc, value, tb, limit=limit, chain=chain):
        print(line, file=file, end="")


def format_exc(limit=None, chain=True):
    """The traceback of the exception being handled, as one string."""
    return "".join(format_exception(sys.exception(), limit=limit, chain=chain))


def print_exc(limit=None, file=None, chain=True):
    """Print the traceback of the exception being handled."""
    print_exception(sys.exception(), limit=limit, file=file, chain=chain)


def print_last(limit=None, file=None, chain=True):
    last = getattr(sys, "last_exc", None)
    if last is None:
        raise ValueError("no last exception")
    print_exception(last, limit=limit, file=file, chain=chain)


def extract_tb(tb, limit=None):
    """The frames of a traceback (`e.__traceback__`)."""
    out = StackSummary()
    if tb is None:
        return out
    out.extend(_limited(_frames_of(tb), limit))
    return out


def format_tb(tb, limit=None):
    if tb is None:
        return []
    return _limited(_blocks(tb), limit)


def print_tb(tb, limit=None, file=None):
    if file is None:
        file = sys.stderr
    for item in format_tb(tb, limit=limit):
        print(item, file=file, end="")


def walk_tb(tb):
    return iter([(None, f.lineno) for f in extract_tb(tb)])


def walk_stack(f):
    """Each frame from `f` (the caller's, None) outwards, with its line."""
    if f is None:
        f = sys._getframe(1)
    out = []
    while f is not None:
        out.append((f, f.f_lineno))
        f = f.f_back
    return iter(out)


def extract_stack(f=None, limit=None):
    """The frames of the code running now, outermost first (`limit`: the
    innermost ones)."""
    if f is None:
        f = sys._getframe(1)
    frames = StackSummary()
    while f is not None:
        frames.append(FrameSummary(f.f_code.co_filename, f.f_lineno, f.f_code.co_name))
        f = f.f_back
    frames.reverse()
    if limit is not None:
        n = len(frames)
        keep = limit if limit >= 0 else 0
        return StackSummary(frames[n - keep:] if keep < n else frames)
    return frames


def format_stack(f=None, limit=None):
    if f is None:
        f = sys._getframe(1)
    return format_list(extract_stack(f, limit=limit))


def print_stack(f=None, limit=None, file=None):
    if f is None:
        f = sys._getframe(1)
    print_list(extract_stack(f, limit=limit), file=file)


def clear_frames(tb):
    pass


class TracebackException:
    """An exception ready to be formatted."""

    def __init__(self, exc_type, exc_value, exc_traceback, *, limit=None, **kwargs):
        self._value = exc_value
        self._limit = limit
        self.exc_type = exc_type
        self.exc_type_str = _type_name(exc_value) if exc_value is not None else "NoneType"
        self.stack = _limited(_frames_of(exc_value), limit)
        cause = getattr(exc_value, "__cause__", None)
        context = getattr(exc_value, "__context__", None)
        self.__cause__ = TracebackException(type(cause), cause, None, limit=limit) if cause is not None else None
        self.__context__ = TracebackException(type(context), context, None, limit=limit) if context is not None else None
        self.__suppress_context__ = bool(getattr(exc_value, "__suppress_context__", False))

    @classmethod
    def from_exception(cls, exc, *args, **kwargs):
        return cls(type(exc), exc, exc.__traceback__, *args, **kwargs)

    def format(self, *, chain=True, **kwargs):
        return iter(format_exception(self._value, limit=self._limit, chain=chain))

    def format_exception_only(self, **kwargs):
        return iter(format_exception_only(self._value))

    def print(self, *, file=None, chain=True, **kwargs):
        print_exception(self._value, limit=self._limit, file=file, chain=chain)

    def __str__(self):
        return str(self._value)
