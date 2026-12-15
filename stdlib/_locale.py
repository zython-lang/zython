"""_locale: the locale services of the C library that `locale` builds on.

A compiled program formats numbers, dates and text with the "C" conventions
in every locale, and text is UTF-8. What `setlocale` reports follows the C
library (glibc): twelve categories, the names `C`, `POSIX` (reported as `C`),
`""` (taken from `LC_ALL`, `LC_<CATEGORY>` and `LANG`), a locale name such as
`en_US.UTF-8`, and the composite string `LC_CTYPE=...;LC_NUMERIC=...;...` that
reports categories set to different names. `nl_langinfo` gives the "C" strings
(and the code set of the `LC_CTYPE` locale); the gettext functions have no
catalogs, so a message is its own translation.
"""

__zy_c_module__ = True

import os

LC_CTYPE = 0
LC_NUMERIC = 1
LC_TIME = 2
LC_COLLATE = 3
LC_MONETARY = 4
LC_MESSAGES = 5
LC_ALL = 6
CHAR_MAX = 127

# nl_langinfo items (glibc <langinfo.h>).
CODESET = 14
RADIXCHAR = 65536
THOUSEP = 65537
ABDAY_1 = 131072
ABDAY_2 = 131073
ABDAY_3 = 131074
ABDAY_4 = 131075
ABDAY_5 = 131076
ABDAY_6 = 131077
ABDAY_7 = 131078
DAY_1 = 131079
DAY_2 = 131080
DAY_3 = 131081
DAY_4 = 131082
DAY_5 = 131083
DAY_6 = 131084
DAY_7 = 131085
ABMON_1 = 131086
ABMON_2 = 131087
ABMON_3 = 131088
ABMON_4 = 131089
ABMON_5 = 131090
ABMON_6 = 131091
ABMON_7 = 131092
ABMON_8 = 131093
ABMON_9 = 131094
ABMON_10 = 131095
ABMON_11 = 131096
ABMON_12 = 131097
MON_1 = 131098
MON_2 = 131099
MON_3 = 131100
MON_4 = 131101
MON_5 = 131102
MON_6 = 131103
MON_7 = 131104
MON_8 = 131105
MON_9 = 131106
MON_10 = 131107
MON_11 = 131108
MON_12 = 131109
AM_STR = 131110
PM_STR = 131111
D_T_FMT = 131112
D_FMT = 131113
T_FMT = 131114
T_FMT_AMPM = 131115
ERA = 131116
ERA_D_FMT = 131118
ALT_DIGITS = 131119
ERA_D_T_FMT = 131120
ERA_T_FMT = 131121
_DATE_FMT = 131180
CRNCYSTR = 262159
YESEXPR = 327680
NOEXPR = 327681

_LANGINFO = {
    131072: "Sun", 131073: "Mon", 131074: "Tue", 131075: "Wed", 131076: "Thu", 131077: "Fri", 131078: "Sat",
    131079: "Sunday", 131080: "Monday", 131081: "Tuesday", 131082: "Wednesday", 131083: "Thursday",
    131084: "Friday", 131085: "Saturday",
    131086: "Jan", 131087: "Feb", 131088: "Mar", 131089: "Apr", 131090: "May", 131091: "Jun", 131092: "Jul",
    131093: "Aug", 131094: "Sep", 131095: "Oct", 131096: "Nov", 131097: "Dec",
    131098: "January", 131099: "February", 131100: "March", 131101: "April", 131102: "May", 131103: "June",
    131104: "July", 131105: "August", 131106: "September", 131107: "October", 131108: "November",
    131109: "December",
    131110: "AM", 131111: "PM",
    131112: "%a %b %e %H:%M:%S %Y", 131113: "%m/%d/%y", 131114: "%H:%M:%S", 131115: "%I:%M:%S %p",
    131116: "", 131118: "", 131119: "", 131120: "", 131121: "",
    131180: "%a %b %e %H:%M:%S %Z %Y",
    65536: ".", 65537: "",
    262159: "-",
    327680: "^[yY]", 327681: "^[nN]",
}

_ALL_CATEGORIES = ["LC_CTYPE", "LC_NUMERIC", "LC_TIME", "LC_COLLATE", "LC_MONETARY", "LC_MESSAGES",
                   "LC_PAPER", "LC_NAME", "LC_ADDRESS", "LC_TELEPHONE", "LC_MEASUREMENT",
                   "LC_IDENTIFICATION"]
# The category numbers: Python's LC_* are 0..6, the C library's others 7..12.
_CATEGORY_NAME = {0: "LC_CTYPE", 1: "LC_NUMERIC", 2: "LC_TIME", 3: "LC_COLLATE", 4: "LC_MONETARY",
                  5: "LC_MESSAGES", 7: "LC_PAPER", 8: "LC_NAME", 9: "LC_ADDRESS", 10: "LC_TELEPHONE",
                  11: "LC_MEASUREMENT", 12: "LC_IDENTIFICATION"}


class Error(Exception):
    pass


def _env(name):
    return os.environ.get(name, "")


_coerced = False


def _from_env(category_name):
    # "" means the environment: LC_ALL, then LC_<CATEGORY>, then LANG.
    for var in ("LC_ALL", category_name, "LANG"):
        v = _env(var)
        if v != "":
            if _coerced and category_name == "LC_CTYPE" and var != "LC_ALL" and (v == "C" or v == "POSIX"):
                return "C.UTF-8"
            return v
    if _coerced and category_name == "LC_CTYPE":
        return "C.UTF-8"
    return "C"


def _initial_ctype():
    global _coerced
    name = _from_env("LC_CTYPE")
    if (name == "C" or name == "POSIX") and _env("LC_ALL") == "":
        # PEP 538: the C locale is coerced to C.UTF-8 (CPython also sets the
        # LC_CTYPE variable, so `setlocale(LC_CTYPE, "")` gives the same).
        _coerced = True
        return "C.UTF-8"
    if name == "POSIX":
        return "C"
    return name


_state = {}
for _n in _ALL_CATEGORIES:
    _state[_n] = "C"
_state["LC_CTYPE"] = _initial_ctype()
if _coerced:
    # The coercion looks at the whole environment: the other categories follow it.
    for _n in _ALL_CATEGORIES:
        if _n != "LC_CTYPE":
            _v = _from_env(_n)
            if _v == "POSIX":
                _v = "C"
            _state[_n] = _v


def _valid_name(name):
    if name == "C" or name == "POSIX" or name == "C.UTF-8" or name == "C.utf8":
        return True
    # language[_TERRITORY][.codeset][@modifier]
    rest = name
    at = rest.find("@")
    if at >= 0:
        mod = rest[at + 1:]
        rest = rest[:at]
        if mod == "" or not mod.replace("_", "").isalnum():
            return False
    dot = rest.find(".")
    if dot >= 0:
        charset = rest[dot + 1:]
        rest = rest[:dot]
        if charset == "" or not charset.replace("-", "").replace("_", "").isalnum():
            return False
    us = rest.find("_")
    lang = rest
    if us >= 0:
        lang = rest[:us]
        terr = rest[us + 1:]
        if len(terr) != 2 or not terr.isalpha() or not terr.isupper():
            return False
    return 2 <= len(lang) <= 3 and lang.isalpha() and lang.islower()


_installed_cache = {}


def _installed(name):
    """Whether the C library would accept the locale: `C`/`POSIX`/`C.UTF-8`, or one
    that is installed (a directory of /usr/lib/locale or a name in its archive)."""
    if name == "C" or name == "POSIX" or name == "C.UTF-8" or name == "C.utf8":
        return True
    if name in _installed_cache:
        return _installed_cache[name]
    base = name
    spelled = []
    dot = base.find(".")
    if dot >= 0:
        stem = base[:dot]
        charset = base[dot + 1:]
        at = charset.find("@")
        mod = ""
        if at >= 0:
            mod = charset[at:]
            charset = charset[:at]
        if charset.lower() == "utf-8" or charset.lower() == "utf8":
            spelled.append(stem + ".utf8" + mod)
            spelled.append(stem + ".UTF-8" + mod)
        else:
            spelled.append(name)
    else:
        spelled.append(name)
    found = False
    for root in ("/usr/lib/locale", "/usr/share/locale"):
        for cand in spelled:
            if os.path.isdir(root + "/" + cand):
                found = True
    if not found:
        try:
            with open("/usr/lib/locale/locale-archive", "rb") as f:
                blob = f.read()
            for cand in spelled:
                if (cand + "\0").encode() in blob:
                    found = True
        except OSError:
            pass
    _installed_cache[name] = found
    return found


def _normal(name):
    if name == "POSIX":
        return "C"
    return name


def _composite():
    first = _state[_ALL_CATEGORIES[0]]
    same = True
    for n in _ALL_CATEGORIES:
        if _state[n] != first:
            same = False
    if same:
        return first
    parts = []
    for n in _ALL_CATEGORIES:
        parts.append(n + "=" + _state[n])
    return ";".join(parts)


def setlocale(category, locale=None):
    """Set (or, with no `locale`, report) the locale of a category."""
    if locale is not None and not isinstance(locale, str):
        raise TypeError("setlocale() argument 2 must be str or None, not " + type(locale).__name__)
    if locale is None:
        if category == LC_ALL:
            return _composite()
        if category in _CATEGORY_NAME:
            return _state[_CATEGORY_NAME[category]]
        raise Error("locale query failed")
    if category != LC_ALL and category not in _CATEGORY_NAME:
        raise Error("unsupported locale setting")
    if category == LC_ALL:
        if locale == "":
            for n in _ALL_CATEGORIES:
                name = _from_env(n)
                if not _valid_name(name) or not _installed(name):
                    raise Error("unsupported locale setting")
            for n in _ALL_CATEGORIES:
                _state[n] = _normal(_from_env(n))
            return _composite()
        if "=" in locale or ";" in locale:
            # A composite string: every category with its name.
            parsed = {}
            for part in locale.split(";"):
                key, eq, val = part.partition("=")
                if eq == "" or key not in _state or not _valid_name(val) or not _installed(val):
                    raise Error("unsupported locale setting")
                parsed[key] = val
            for n in _ALL_CATEGORIES:
                if n not in parsed:
                    raise Error("unsupported locale setting")
            for n in _ALL_CATEGORIES:
                _state[n] = _normal(parsed[n])
            return _composite()
        if not _valid_name(locale) or not _installed(locale):
            raise Error("unsupported locale setting")
        for n in _ALL_CATEGORIES:
            _state[n] = _normal(locale)
        return _composite()
    cname = _CATEGORY_NAME[category]
    name = locale
    if name == "":
        name = _from_env(cname)
    if not _valid_name(name) or not _installed(name):
        raise Error("unsupported locale setting")
    _state[cname] = _normal(name)
    return _state[cname]


def localeconv():
    """The number and currency conventions of the "C" locale."""
    return {
        "int_curr_symbol": "",
        "currency_symbol": "",
        "mon_decimal_point": "",
        "mon_thousands_sep": "",
        "mon_grouping": [],
        "positive_sign": "",
        "negative_sign": "",
        "int_frac_digits": CHAR_MAX,
        "frac_digits": CHAR_MAX,
        "p_cs_precedes": CHAR_MAX,
        "p_sep_by_space": CHAR_MAX,
        "n_cs_precedes": CHAR_MAX,
        "n_sep_by_space": CHAR_MAX,
        "p_sign_posn": CHAR_MAX,
        "n_sign_posn": CHAR_MAX,
        "decimal_point": ".",
        "thousands_sep": "",
        "grouping": [],
    }


def _codeset():
    name = _state["LC_CTYPE"]
    dot = name.find(".")
    if dot < 0:
        return "ANSI_X3.4-1968"
    charset = name[dot + 1:]
    at = charset.find("@")
    if at >= 0:
        charset = charset[:at]
    if charset.lower() == "utf-8" or charset.lower() == "utf8":
        return "UTF-8"
    return charset.upper()


def nl_langinfo(key):
    """The "C" locale's string for a `nl_langinfo` item (the code set of LC_CTYPE for CODESET)."""
    if key == CODESET:
        return _codeset()
    if key in _LANGINFO:
        return _LANGINFO[key]
    raise ValueError("unsupported langinfo constant")


def strcoll(os1, os2):
    """Compare two texts as the "C" locale does: by code point."""
    n = min(len(os1), len(os2))
    i = 0
    while i < n:
        a = ord(os1[i])
        b = ord(os2[i])
        if a < b:
            return -1
        if a > b:
            return 1
        i += 1
    if len(os1) < len(os2):
        return -1
    if len(os1) > len(os2):
        return 1
    return 0


def strxfrm(string):
    """The key that orders texts as `strcoll` does: the text itself in "C"."""
    return string


def getencoding():
    """The locale's encoding (the code set of LC_CTYPE)."""
    return _codeset()


def _getdefaultlocale():
    """(language code, encoding) from the environment, as `locale` expects."""
    for var in ("LC_ALL", "LC_CTYPE", "LANG", "LANGUAGE"):
        v = _env(var)
        if v != "":
            code = v.partition(":")[0].partition(".")[0].partition("@")[0]
            if code == "C" or code == "POSIX":
                return (None, None)
            return (code, _codeset())
    return (None, None)


# ---- gettext (no catalogs: a message is its own translation) ----

_textdomain = "messages"
_bindings = {}
_codesets = {}


def gettext(msg):
    return msg


def dgettext(domain, msg):
    return msg


def dcgettext(domain, msg, category):
    return msg


def textdomain(domain):
    global _textdomain
    if domain is not None:
        _textdomain = domain
    return _textdomain


def bindtextdomain(domain, dirname):
    if domain == "":
        raise Error("domain must be a non-empty string")
    if dirname is not None:
        _bindings[domain] = dirname
    if domain in _bindings:
        return _bindings[domain]
    return "/usr/share/locale"


def bind_textdomain_codeset(domain, codeset):
    if domain == "":
        raise Error("domain must be a non-empty string")
    if codeset is not None:
        _codesets[domain] = codeset
    if domain in _codesets:
        return _codesets[domain]
    return None
