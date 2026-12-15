"""Parts of `sys` written in Python (the rest is native)."""

import os
import _zyframe

prefix = "/usr"
base_prefix = "/usr"
exec_prefix = "/usr"
base_exec_prefix = "/usr"
platlibdir = "lib"
dont_write_bytecode = True
hexversion = 0x030E07F0
abiflags = ""
api_version = 1013
float_repr_style = "short"


def _utf8_mode():
    """PEP 540: PYTHONUTF8=1 or 0 decides; otherwise UTF-8 mode is on exactly when
    the LC_CTYPE locale (LC_ALL, LC_CTYPE, LANG) is C, POSIX or not set."""
    v = os.environ.get("PYTHONUTF8", "")
    if v == "1":
        return 1
    if v == "0":
        return 0
    name = ""
    for var in ("LC_ALL", "LC_CTYPE", "LANG"):
        x = os.environ.get(var, "")
        if x != "":
            name = x
            break
    if name == "" or name == "C" or name == "POSIX":
        return 1
    return 0


class _Flags:
    """`sys.flags`: the interpreter's command-line flags (none are set)."""

    def __init__(self):
        self.debug = 0
        self.inspect = 0
        self.interactive = 0
        self.optimize = 0
        self.dont_write_bytecode = 1
        self.no_user_site = 0
        self.no_site = 0
        self.ignore_environment = 0
        self.verbose = 0
        self.bytes_warning = 0
        self.quiet = 0
        self.hash_randomization = 1
        self.isolated = 0
        self.dev_mode = False
        self.utf8_mode = _utf8_mode()
        self.warn_default_encoding = 0
        self.safe_path = False
        self.int_max_str_digits = 0


flags = _Flags()


def _implementation():
    """`sys.implementation` (PEP 421): a `types.SimpleNamespace`, whose type
    CPython's own `types` takes as `SimpleNamespace`. Its private
    `_multiarch` is the platform triple (`x86_64-linux-gnu`, `darwin`)."""
    import sys
    from types import SimpleNamespace
    multiarch = ""
    if sys.platform == "linux":
        multiarch = os.uname().machine + "-linux-gnu"
    elif sys.platform == "darwin":
        multiarch = "darwin"
    return SimpleNamespace(name="cpython", cache_tag="cpython-" + str(sys.version_info[0]) + str(sys.version_info[1]),
                           version=sys.version_info, hexversion=hexversion, _multiarch=multiarch)


implementation = _implementation()


class _HashInfo:
    """`sys.hash_info`: the parameters of the numeric hash."""

    def __init__(self):
        self.width = 64
        self.modulus = 2305843009213693951
        self.inf = 314159
        self.nan = 0
        self.imag = 1000003
        self.algorithm = "siphash13"
        self.hash_bits = 64
        self.seed_bits = 128
        self.cutoff = 0


hash_info = _HashInfo()


class _FloatInfo:
    """`sys.float_info`: the properties of the float type."""

    def __init__(self):
        self.max = 1.7976931348623157e+308
        self.max_exp = 1024
        self.max_10_exp = 308
        self.min = 2.2250738585072014e-308
        self.min_exp = -1021
        self.min_10_exp = -307
        self.dig = 15
        self.mant_dig = 53
        self.epsilon = 2.220446049250313e-16
        self.radix = 2
        self.rounds = 1


float_info = _FloatInfo()


class _IntInfo:
    """`sys.int_info`: how integers are stored."""

    def __init__(self):
        self.bits_per_digit = 30
        self.sizeof_digit = 4
        self.default_max_str_digits = 4300
        self.str_digits_check_threshold = 640


int_info = _IntInfo()
maxunicode = 1114111


def intern(string):
    """The string itself (strings are values here)."""
    return string


class _Code:
    """The code of a frame: where it is and its name."""

    def __init__(self, filename, name):
        self.co_filename = filename
        self.co_name = name
        self.co_qualname = name
        self.co_firstlineno = 0


# The globals of each module as its frames give them (`f_globals`): one
# dict per module, kept, so what is stored there stays
# (`__warningregistry__`).
_module_globals = {}


def _globals_of(module, filename):
    g = _module_globals.get(module)
    if g is None:
        # (A module's globals hold values of any type.)
        g: dict[str, object] = {"__name__": module, "__file__": filename}
        _module_globals[module] = g
    return g


class _Frame:
    """A frame of the call stack (`_getframe`): its code, its line, its
    module's globals and the frame that called it."""

    def __init__(self, filename, name, lineno, module, back):
        self.f_code = _Code(filename, name)
        self.f_lineno = lineno
        self.f_globals = _globals_of(module, filename)
        self.f_locals = self.f_globals if name == "<module>" else {}
        self.f_back = back
        self.f_lasti = -1
        self.f_trace = None


def _getframe(depth=0):
    """The frame `depth` calls up from the caller (0: the caller's own)."""
    # Level 0 is this function's own frame (the stack is read here, not in
    # a function it calls: that one would be level 0).
    n = _zyframe.count()
    if depth < 0 or depth + 1 >= n:
        raise ValueError("call stack is not deep enough")
    frame = None
    level = n - 1
    while level > depth:
        frame = _Frame(_zyframe.file(level), _zyframe.name(level),
                       _zyframe.line(level), _zyframe.module(level), frame)
        level -= 1
    return frame


def _getframemodulename(depth=0):
    """The module of the frame `depth` calls up from the caller."""
    # (`_getframe` counts this function's frame too.)
    return _getframe(depth + 1).f_globals["__name__"]


def getfilesystemencoding():
    """The encoding of file names: UTF-8."""
    return "utf-8"


def getfilesystemencodeerrors():
    """How file names that are not UTF-8 are decoded."""
    return "surrogateescape"


_int_max_str_digits = 4300


def get_int_max_str_digits():
    """The limit on digits in conversions between int and str."""
    return _int_max_str_digits


def set_int_max_str_digits(maxdigits):
    """Set the limit on digits in conversions between int and str."""
    global _int_max_str_digits
    if maxdigits != 0 and maxdigits < 640:
        raise ValueError("maxdigits must be >= 640 or 0 for unlimited")
    _int_max_str_digits = maxdigits


def getsizeof(obj, default=None):
    """Roughly what CPython's `sys.getsizeof` gives for `obj` (Zython's
    objects are laid out otherwise): its header and its items."""
    if obj is None or isinstance(obj, bool):
        return 28 if isinstance(obj, bool) else 16
    if isinstance(obj, int):
        n = abs(obj)
        digits = 1
        while n >= (1 << 30):
            n >>= 30
            digits += 1
        return 24 + 4 * digits
    if isinstance(obj, float):
        return 24
    if isinstance(obj, str):
        return 41 + len(obj) if obj.isascii() else 74 + 4 * len(obj)
    if isinstance(obj, (bytes, bytearray)):
        return 33 + len(obj)
    if isinstance(obj, tuple):
        return 40 + 8 * len(obj)
    if isinstance(obj, list):
        return 56 + 8 * len(obj)
    if isinstance(obj, (set, frozenset)):
        return 216 if len(obj) <= 4 else 216 + 32 * len(obj)
    if isinstance(obj, dict):
        return 64 if not obj else 184 + 40 * len(obj)
    return 56
