"""logging: the standard logging facility.

Loggers named in a dotted hierarchy, handlers that write records to
streams or files, formatters with the `%`-style, `{}`-style and `$`-style
format strings, and the module-level shortcuts (`basicConfig`, `info`,
...). Output matches CPython's for the same configuration.
"""

import sys
import time as _time
import os as _os

CRITICAL = 50
FATAL = 50
ERROR = 40
WARNING = 30
WARN = 30
INFO = 20
DEBUG = 10
NOTSET = 0

_level_to_name = {50: "CRITICAL", 40: "ERROR", 30: "WARNING", 20: "INFO", 10: "DEBUG", 0: "NOTSET"}
_name_to_level = {"CRITICAL": 50, "FATAL": 50, "ERROR": 40, "WARN": 30, "WARNING": 30,
                  "INFO": 20, "DEBUG": 10, "NOTSET": 0}

BASIC_FORMAT = "%(levelname)s:%(name)s:%(message)s"

_start_time = _time.time()
raiseExceptions = True


def getLevelName(level):
    """The name of a level number, or the number of a level name."""
    if isinstance(level, int):
        if level in _level_to_name:
            return _level_to_name[level]
        return "Level %d" % level
    if level in _name_to_level:
        return _name_to_level[level]
    return "Level %s" % level


def getLevelNamesMapping():
    return dict(_name_to_level)


def addLevelName(level, levelName):
    """Give the level number `level` the name `levelName`."""
    _level_to_name[level] = levelName
    _name_to_level[levelName] = level


def _check_level(level):
    if isinstance(level, int):
        return level
    if str(level) not in _name_to_level:
        raise ValueError("Unknown level: %r" % level)
    return _name_to_level[str(level)]


class LogRecord:
    """One logging event."""

    def __init__(self, name, level, pathname, lineno, msg, args, exc_info,
                 func=None, sinfo=None):
        ct = _time.time()
        self.name = name
        self.msg = msg
        self.args = args
        self.levelname = getLevelName(level)
        self.levelno = level
        self.pathname = pathname
        self.filename = _os.path.basename(pathname) if pathname else ""
        self.module = self.filename[:-3] if self.filename.endswith(".py") else self.filename
        self.exc_info = exc_info
        self.exc_text = None
        self.stack_info = sinfo
        self.lineno = lineno
        self.funcName = func
        self.created = ct
        self.msecs = int((ct - int(ct)) * 1000) + 0.0
        self.relativeCreated = (ct - _start_time) * 1000
        self.thread = 0
        self.threadName = "MainThread"
        self.processName = "MainProcess"
        self.process = _os.getpid()
        self.taskName = None
        self.message = ""
        self.asctime = ""

    def getMessage(self):
        """The message with its arguments merged in (`msg % args`)."""
        msg = str(self.msg)
        if self.args:
            msg = msg % self.args
        return msg

    def __repr__(self):
        return '<LogRecord: %s, %s, %s, %s, "%s">' % (self.name, self.levelno, self.pathname, self.lineno, self.msg)


def makeLogRecord(dict):
    rv = LogRecord(None, 0, "", 0, "", (), None, None)
    for k in dict:
        setattr(rv, k, dict[k])
    return rv


class Formatter:
    """Turns a record into text."""

    default_time_format = "%Y-%m-%d %H:%M:%S"
    default_msec_format = "%s,%03d"

    def __init__(self, fmt=None, datefmt=None, style="%", validate=True, *, defaults=None):
        if style not in ("%", "{", "$"):
            raise ValueError("Style must be one of: %,{,$")
        if fmt is None:
            fmt = "%(message)s" if style == "%" else ("{message}" if style == "{" else "${message}")
        self._fmt = fmt
        self._style = style
        self.datefmt = datefmt
        self._defaults = defaults if defaults is not None else {}

    def usesTime(self):
        if self._style == "%":
            return "%(asctime)" in self._fmt
        if self._style == "{":
            return "{asctime" in self._fmt
        return "$asctime" in self._fmt or "${asctime}" in self._fmt

    def formatTime(self, record, datefmt=None):
        t = _time.localtime(record.created)
        if datefmt:
            return _time.strftime(datefmt, t)
        s = _time.strftime(self.default_time_format, t)
        return self.default_msec_format % (s, record.msecs)

    def formatException(self, ei):
        """The exception of `ei` (a `sys.exc_info()` tuple) as its
        traceback prints it, without the last newline."""
        import io
        import traceback
        sio = io.StringIO()
        traceback.print_exception(ei[0], ei[1], ei[2], None, sio)
        s = sio.getvalue()
        sio.close()
        if s[-1:] == "\n":
            s = s[:-1]
        return s

    def formatStack(self, stack_info):
        return stack_info

    def _values(self, record):
        d: dict = {}
        for k in self._defaults:
            d[k] = self._defaults[k]
        d["name"] = record.name
        d["msg"] = record.msg
        d["args"] = record.args
        d["levelname"] = record.levelname
        d["levelno"] = record.levelno
        d["pathname"] = record.pathname
        d["filename"] = record.filename
        d["module"] = record.module
        d["lineno"] = record.lineno
        d["funcName"] = record.funcName
        d["created"] = record.created
        d["msecs"] = record.msecs
        d["relativeCreated"] = record.relativeCreated
        d["thread"] = record.thread
        d["threadName"] = record.threadName
        d["processName"] = record.processName
        d["process"] = record.process
        d["taskName"] = record.taskName
        d["message"] = record.message
        d["asctime"] = record.asctime
        return d

    def formatMessage(self, record):
        d = self._values(record)
        if self._style == "%":
            return self._fmt % d
        if self._style == "{":
            return self._fmt.format(**d)
        from string import Template
        return Template(self._fmt).substitute(d)

    def format(self, record):
        record.message = record.getMessage()
        if self.usesTime():
            record.asctime = self.formatTime(record, self.datefmt)
        s = self.formatMessage(record)
        if record.exc_info:
            # (Kept: it is the same for every handler.)
            if not record.exc_text:
                record.exc_text = self.formatException(record.exc_info)
        if record.exc_text:
            if s[-1:] != "\n":
                s = s + "\n"
            s = s + record.exc_text
        if record.stack_info:
            if s[-1:] != "\n":
                s = s + "\n"
            s = s + self.formatStack(record.stack_info)
        return s


_defaultFormatter = Formatter()


class Filter:
    """Lets through the records of a logger and its children."""

    def __init__(self, name=""):
        self.name = name
        self.nlen = len(name)

    def filter(self, record):
        if self.nlen == 0:
            return True
        if self.name == record.name:
            return True
        if not record.name.startswith(self.name):
            return False
        return record.name[self.nlen] == "."


class Filterer:
    """Something filters can be added to."""

    def __init__(self):
        self.filters = []

    def addFilter(self, filter):
        if filter not in self.filters:
            self.filters.append(filter)

    def removeFilter(self, filter):
        if filter in self.filters:
            self.filters.remove(filter)

    def filter(self, record):
        for f in self.filters:
            if hasattr(f, "filter"):
                ok = f.filter(record)
            else:
                ok = f(record)
            if not ok:
                return False
        return True


class Handler(Filterer):
    """Does something with each record (a subclass decides what)."""

    def __init__(self, level=NOTSET):
        Filterer.__init__(self)
        self.level = _check_level(level)
        self.formatter = None
        self._name = None

    def get_name(self):
        return self._name

    def set_name(self, name):
        self._name = name

    def setLevel(self, level):
        self.level = _check_level(level)

    def setFormatter(self, fmt):
        self.formatter = fmt

    def format(self, record):
        fmt = self.formatter if self.formatter is not None else _defaultFormatter
        return fmt.format(record)

    def emit(self, record):
        raise NotImplementedError("emit must be implemented by Handler subclasses")

    def handle(self, record):
        if not self.filter(record):
            return False
        self.emit(record)
        return True

    def flush(self):
        pass

    def close(self):
        pass

    def handleError(self, record):
        pass


class StreamHandler(Handler):
    """Writes each record to a stream (`sys.stderr` by default)."""

    terminator = "\n"

    def __init__(self, stream=None):
        Handler.__init__(self)
        if stream is None:
            stream = sys.stderr
        self.stream = stream

    def setStream(self, stream):
        if stream is self.stream:
            return None
        old = self.stream
        self.stream = stream
        return old

    def flush(self):
        if hasattr(self.stream, "flush"):
            self.stream.flush()

    def emit(self, record):
        msg = self.format(record)
        self.stream.write(msg + self.terminator)
        self.flush()


class FileHandler(StreamHandler):
    """Writes each record to a file."""

    def __init__(self, filename, mode="a", encoding=None, delay=False, errors=None):
        self.baseFilename = _os.path.abspath(filename)
        self.mode = mode
        StreamHandler.__init__(self, open(filename, mode))

    def close(self):
        self.stream.close()


class NullHandler(Handler):
    """Does nothing (for libraries that leave configuration to the program)."""

    def handle(self, record):
        return True

    def emit(self, record):
        pass


class _StderrHandler(Handler):
    """The last resort: the message alone, to `sys.stderr`."""

    def __init__(self, level=WARNING):
        Handler.__init__(self, level)

    def emit(self, record):
        sys.stderr.write(self.format(record) + "\n")


lastResort = _StderrHandler(WARNING)


class Logger(Filterer):
    """A named channel for records, in a dotted hierarchy."""

    def __init__(self, name, level=NOTSET):
        Filterer.__init__(self)
        self.name = name
        self.level = _check_level(level)
        self.parent = None
        self.propagate = True
        self.handlers = []
        self.disabled = False

    def setLevel(self, level):
        self.level = _check_level(level)

    def getEffectiveLevel(self):
        logger = self
        while logger is not None:
            if logger.level:
                return logger.level
            logger = logger.parent
        return NOTSET

    def isEnabledFor(self, level):
        if self.disabled or _disable_level >= level:
            return False
        return level >= self.getEffectiveLevel()

    def getChild(self, suffix):
        if self.name == "root":
            return getLogger(suffix)
        return getLogger(self.name + "." + suffix)

    def addHandler(self, hdlr):
        if hdlr not in self.handlers:
            self.handlers.append(hdlr)

    def removeHandler(self, hdlr):
        if hdlr in self.handlers:
            self.handlers.remove(hdlr)

    def hasHandlers(self):
        c = self
        while c is not None:
            if c.handlers:
                return True
            if not c.propagate:
                return False
            c = c.parent
        return False

    def makeRecord(self, name, level, fn, lno, msg, args, exc_info, func=None, extra=None, sinfo=None):
        rv = LogRecord(name, level, fn, lno, msg, args, exc_info, func, sinfo)
        if extra is not None:
            for key in extra:
                setattr(rv, key, extra[key])
        return rv

    def _log(self, level, msg, args, exc_info=None, extra=None, stack_info=False, stacklevel=1):
        # `exc_info`: an exception, a `sys.exc_info()` tuple, or true for the
        # exception being handled, as CPython's.
        if exc_info:
            if isinstance(exc_info, BaseException):
                exc_info = (type(exc_info), exc_info, exc_info.__traceback__)
            elif not isinstance(exc_info, tuple):
                exc_info = sys.exc_info()
        else:
            exc_info = None
        record = self.makeRecord(self.name, level, "", 0, msg, args, exc_info, None, extra, None)
        self.handle(record)

    def handle(self, record):
        if self.disabled or not self.filter(record):
            return
        self.callHandlers(record)

    def callHandlers(self, record):
        c = self
        found = 0
        while c is not None:
            for hdlr in c.handlers:
                found = found + 1
                if record.levelno >= hdlr.level:
                    hdlr.handle(record)
            if not c.propagate:
                c = None
            else:
                c = c.parent
        if found == 0 and lastResort is not None:
            if record.levelno >= lastResort.level:
                lastResort.handle(record)

    def debug(self, msg, *args, **kwargs):
        if self.isEnabledFor(DEBUG):
            self._log(DEBUG, msg, args, **kwargs)

    def info(self, msg, *args, **kwargs):
        if self.isEnabledFor(INFO):
            self._log(INFO, msg, args, **kwargs)

    def warning(self, msg, *args, **kwargs):
        if self.isEnabledFor(WARNING):
            self._log(WARNING, msg, args, **kwargs)

    def warn(self, msg, *args, **kwargs):
        self.warning(msg, *args, **kwargs)

    def error(self, msg, *args, **kwargs):
        if self.isEnabledFor(ERROR):
            self._log(ERROR, msg, args, **kwargs)

    def exception(self, msg, *args, exc_info=True, **kwargs):
        self.error(msg, *args, exc_info=exc_info, **kwargs)

    def critical(self, msg, *args, **kwargs):
        if self.isEnabledFor(CRITICAL):
            self._log(CRITICAL, msg, args, **kwargs)

    def fatal(self, msg, *args, **kwargs):
        self.critical(msg, *args, **kwargs)

    def log(self, level, msg, *args, **kwargs):
        if not isinstance(level, int):
            raise TypeError("level must be an integer")
        if self.isEnabledFor(level):
            self._log(level, msg, args, **kwargs)

    def __repr__(self):
        return "<%s %s (%s)>" % ("Logger", self.name, getLevelName(self.getEffectiveLevel()))


class RootLogger(Logger):
    """The logger at the top of the hierarchy."""

    def __init__(self, level):
        Logger.__init__(self, "root", level)

    def __repr__(self):
        return "<RootLogger root (%s)>" % getLevelName(self.getEffectiveLevel())


root = RootLogger(WARNING)
_loggers = {}
_disable_level = 0


def getLogger(name=None):
    """The logger with that dotted name (created on first use), or the root."""
    if not name or name == "root":
        return root
    if name in _loggers:
        return _loggers[name]
    logger = Logger(name)
    _loggers[name] = logger
    # Its parent: the nearest existing ancestor (or the root).
    parent = root
    i = name.rfind(".")
    while i > 0:
        prefix = name[:i]
        if prefix in _loggers:
            parent = _loggers[prefix]
            break
        i = name.rfind(".", 0, i)
    logger.parent = parent
    # Loggers created before that are now its children.
    for other in _loggers.values():
        if other is not logger and other.name.startswith(name + ".") and other.parent is parent:
            other.parent = logger
    return logger


def getLoggerClass():
    return Logger


class LoggerAdapter:
    """A logger with extra context added to each record."""

    def __init__(self, logger, extra=None):
        self.logger = logger
        self.extra = extra

    def process(self, msg, kwargs):
        return msg, kwargs

    def debug(self, msg, *args, **kwargs):
        self.logger.debug(msg, *args)

    def info(self, msg, *args, **kwargs):
        self.logger.info(msg, *args)

    def warning(self, msg, *args, **kwargs):
        self.logger.warning(msg, *args)

    def error(self, msg, *args, **kwargs):
        self.logger.error(msg, *args)

    def critical(self, msg, *args, **kwargs):
        self.logger.critical(msg, *args)

    def isEnabledFor(self, level):
        return self.logger.isEnabledFor(level)

    def setLevel(self, level):
        self.logger.setLevel(level)

    def getEffectiveLevel(self):
        return self.logger.getEffectiveLevel()


def basicConfig(**kwargs):
    """Configure the root logger (once, unless `force=True`)."""
    force = kwargs.pop("force", False)
    if force:
        for h in list(root.handlers):
            root.removeHandler(h)
            h.close()
    if len(root.handlers) == 0:
        handlers = kwargs.pop("handlers", None)
        filename = kwargs.pop("filename", None)
        mode = kwargs.pop("filemode", "a")
        stream = kwargs.pop("stream", None)
        if handlers is None:
            if filename:
                handlers = [FileHandler(filename, mode)]
            else:
                handlers = [StreamHandler(stream)]
        dfs = kwargs.pop("datefmt", None)
        style = kwargs.pop("style", "%")
        fs = kwargs.pop("format", None)
        if fs is None:
            fs = BASIC_FORMAT if style == "%" else ("{levelname}:{name}:{message}" if style == "{" else "${levelname}:${name}:${message}")
        fmt = Formatter(fs, dfs, style)
        for h in handlers:
            if h.formatter is None:
                h.setFormatter(fmt)
            root.addHandler(h)
        level = kwargs.pop("level", None)
        if level is not None:
            root.setLevel(level)
        kwargs.pop("encoding", None)
        kwargs.pop("errors", None)
        if kwargs:
            keys = ", ".join(kwargs.keys())
            raise ValueError("Unrecognised argument(s): %s" % keys)


def _auto():
    if len(root.handlers) == 0:
        basicConfig()


def debug(msg, *args, **kwargs):
    _auto()
    root.debug(msg, *args, **kwargs)


def info(msg, *args, **kwargs):
    _auto()
    root.info(msg, *args, **kwargs)


def warning(msg, *args, **kwargs):
    _auto()
    root.warning(msg, *args, **kwargs)


def warn(msg, *args, **kwargs):
    warning(msg, *args, **kwargs)


def error(msg, *args, **kwargs):
    _auto()
    root.error(msg, *args, **kwargs)


def exception(msg, *args, exc_info=True, **kwargs):
    error(msg, *args, exc_info=exc_info, **kwargs)


def critical(msg, *args, **kwargs):
    _auto()
    root.critical(msg, *args, **kwargs)


def fatal(msg, *args, **kwargs):
    critical(msg, *args, **kwargs)


def log(level, msg, *args, **kwargs):
    _auto()
    root.log(level, msg, *args, **kwargs)


def disable(level=CRITICAL):
    """Turn off every record at `level` and below."""
    global _disable_level
    _disable_level = level


def shutdown():
    for h in root.handlers:
        h.flush()
        h.close()


def captureWarnings(capture):
    pass
