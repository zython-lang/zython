"""datetime: dates, times and the differences between them.

Dates use the proleptic Gregorian calendar (days counted from 0001-01-01,
like CPython). A `datetime` or `time` is naive unless it carries a `tzinfo`
(for example a fixed-offset `timezone`, or `UTC`); `now()` and
`fromtimestamp()` give local time unless a time zone is passed.
"""

import time as _time
from typing import Any
from collections import namedtuple

IsoCalendarDate = namedtuple("datetime.IsoCalendarDate", ["year", "week", "weekday"])

MINYEAR = 1
MAXYEAR = 9999

_DAYS_IN_MONTH = [0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
_DAYS_BEFORE_MONTH = [0, 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334]
_MONTH_NAMES = ["", "January", "February", "March", "April", "May", "June", "July",
                "August", "September", "October", "November", "December"]
_DAY_NAMES = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]


def _is_leap(year):
    return year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)


def _days_in_month(year, month):
    if month == 2 and _is_leap(year):
        return 29
    return _DAYS_IN_MONTH[month]


def _days_before_year(year):
    y = year - 1
    return y * 365 + y // 4 - y // 100 + y // 400


def _days_before_month(year, month):
    return _DAYS_BEFORE_MONTH[month] + (1 if month > 2 and _is_leap(year) else 0)


def _ymd2ord(year, month, day):
    return _days_before_year(year) + _days_before_month(year, month) + day


def _ord2ymd(n):
    """(year, month, day) of the proleptic Gregorian ordinal `n` (1 = 0001-01-01)."""
    n -= 1
    n400 = n // 146097
    n = n % 146097
    year = n400 * 400 + 1
    n100 = n // 36524
    n = n % 36524
    n4 = n // 1461
    n = n % 1461
    n1 = n // 365
    n = n % 365
    year += n100 * 100 + n4 * 4 + n1
    if n1 == 4 or n100 == 4:
        return (year - 1, 12, 31)
    leap = n1 == 3 and (n4 != 24 or n100 == 3)
    month = (n + 50) >> 5
    preceding = _DAYS_BEFORE_MONTH[month] + (1 if month > 2 and leap else 0)
    if preceding > n:
        month -= 1
        preceding -= _DAYS_IN_MONTH[month] + (1 if month == 2 and leap else 0)
    n -= preceding
    return (year, month, n + 1)


def _check_date(year, month, day):
    if year < MINYEAR or year > MAXYEAR:
        raise ValueError("year must be in 1..9999, not " + str(year))
    if month < 1 or month > 12:
        raise ValueError("month must be in 1..12, not " + str(month))
    if day < 1 or day > _days_in_month(year, month):
        raise ValueError("day " + str(day) + " must be in range 1.." + str(_days_in_month(year, month)) + " for month " + str(month) + " in year " + str(year))


def _check_time(hour, minute, second, microsecond):
    if hour < 0 or hour > 23:
        raise ValueError("hour must be in 0..23, not " + str(hour))
    if minute < 0 or minute > 59:
        raise ValueError("minute must be in 0..59, not " + str(minute))
    if second < 0 or second > 59:
        raise ValueError("second must be in 0..59, not " + str(second))
    if microsecond < 0 or microsecond > 999999:
        raise ValueError("microsecond must be in 0..999999, not " + str(microsecond))


def _iso_time(h, m, s, us, timespec):
    """`HH:MM[:SS[.fff[fff]]]` for isoformat(timespec=...)."""
    if timespec == "auto":
        out = _pad(h, 2) + ":" + _pad(m, 2) + ":" + _pad(s, 2)
        if us != 0:
            out += "." + _pad(us, 6)
        return out
    if timespec == "hours":
        return _pad(h, 2)
    if timespec == "minutes":
        return _pad(h, 2) + ":" + _pad(m, 2)
    if timespec == "seconds":
        return _pad(h, 2) + ":" + _pad(m, 2) + ":" + _pad(s, 2)
    if timespec == "milliseconds":
        return _pad(h, 2) + ":" + _pad(m, 2) + ":" + _pad(s, 2) + "." + _pad(us // 1000, 3)
    if timespec == "microseconds":
        return _pad(h, 2) + ":" + _pad(m, 2) + ":" + _pad(s, 2) + "." + _pad(us, 6)
    raise ValueError("Unknown timespec value")


def _tname(o):
    """`'datetime.date'`, `'int'`...: a type name as CPython quotes it in TypeError texts."""
    if isinstance(o, datetime):
        return "'datetime.datetime'"
    if isinstance(o, date):
        return "'datetime.date'"
    if isinstance(o, timedelta):
        return "'datetime.timedelta'"
    if isinstance(o, time):
        return "'datetime.time'"
    return "'" + type(o).__name__ + "'"


def _pad(n, width):
    s = str(n)
    while len(s) < width:
        s = "0" + s
    return s


def _format(fmt, year, month, day, hour, minute, second, microsecond, zoff="", zname=""):
    """strftime over the fields (C-locale names, like CPython by default)."""
    out = ""
    i = 0
    n = len(fmt)
    wd = (_ymd2ord(year, month, day) + 6) % 7
    while i < n:
        ch = fmt[i]
        if ch != "%" or i + 1 >= n:
            out += ch
            i += 1
            continue
        c = fmt[i + 1]
        i += 2
        if c == "Y":
            out += _pad(year, 4)
        elif c == "y":
            out += _pad(year % 100, 2)
        elif c == "m":
            out += _pad(month, 2)
        elif c == "d":
            out += _pad(day, 2)
        elif c == "H":
            out += _pad(hour, 2)
        elif c == "I":
            h12 = hour % 12
            out += _pad(12 if h12 == 0 else h12, 2)
        elif c == "p":
            out += "AM" if hour < 12 else "PM"
        elif c == "M":
            out += _pad(minute, 2)
        elif c == "S":
            out += _pad(second, 2)
        elif c == "f":
            out += _pad(microsecond, 6)
        elif c == "j":
            out += _pad(_days_before_month(year, month) + day, 3)
        elif c == "a":
            out += _DAY_NAMES[wd][:3]
        elif c == "A":
            out += _DAY_NAMES[wd]
        elif c == "b" or c == "h":
            out += _MONTH_NAMES[month][:3]
        elif c == "B":
            out += _MONTH_NAMES[month]
        elif c == "w":
            out += str((wd + 1) % 7)
        elif c == "u":
            out += str(wd + 1)
        elif c == "U":
            yday = _days_before_month(year, month) + day - 1
            out += _pad((yday + 7 - (wd + 1) % 7) // 7, 2)
        elif c == "W":
            yday = _days_before_month(year, month) + day - 1
            out += _pad((yday + 7 - wd) // 7, 2)
        elif c == "c":
            out += _format("%a %b %e %H:%M:%S %Y", year, month, day, hour, minute, second, microsecond)
        elif c == "x":
            out += _format("%m/%d/%y", year, month, day, hour, minute, second, microsecond)
        elif c == "X":
            out += _format("%H:%M:%S", year, month, day, hour, minute, second, microsecond)
        elif c == "e":
            ds = str(day)
            out += (" " + ds) if day < 10 else ds
        elif c == "F":
            out += _format("%Y-%m-%d", year, month, day, hour, minute, second, microsecond)
        elif c == "T":
            out += _format("%H:%M:%S", year, month, day, hour, minute, second, microsecond)
        elif c == "z":
            out += zoff
        elif c == "Z":
            out += zname
        elif c == "%":
            out += "%"
        else:
            out += "%" + c
    return out


def _take_num(s, j, lo, hi, max_digits, min_digits=1, allow_space=False):
    """Up to `max_digits` digits at s[j:] whose value is within lo..hi: the longest that fits (like CPython's regexes)."""
    k = j
    if allow_space and k < len(s) and s[k] == " ":
        k += 1
    start = k
    while k < len(s) and (k - start) < max_digits and s[k].isdigit():
        k += 1
    n = k - start
    while n >= min_digits:
        v = int(s[start:start + n])
        if v >= lo and v <= hi:
            return (v, start + n)
        n -= 1
    return (-1, j)


def _take_name(s, j, names, abbr):
    """The index of the name (full, or 3-letter abbreviation when `abbr`; any case) found at s[j:]."""
    low = s[j:].lower()
    best = -1
    best_len = 0
    for idx in range(len(names)):
        name = names[idx].lower()
        if len(name) == 0:
            continue
        cand = name[:3] if abbr else name
        if low.startswith(cand) and len(cand) > best_len:
            best = idx
            best_len = len(cand)
    return (best, j + best_len)


def _strptime_parse(s, fmt):
    year = 1900
    month = 1
    day = 1
    hour = 0
    minute = 0
    second = 0
    us = 0
    pm = -1
    h12 = -1
    julian = -1
    tz = None
    bad = ValueError("time data " + repr(s) + " does not match format " + repr(fmt))
    i = 0
    j = 0
    n = len(fmt)
    while i < n:
        c = fmt[i]
        if c == " " or c == "\t" or c == "\n":
            while i < n and (fmt[i] == " " or fmt[i] == "\t" or fmt[i] == "\n"):
                i += 1
            if j >= len(s) or not s[j].isspace():
                raise bad
            while j < len(s) and s[j].isspace():
                j += 1
            continue
        if c != "%":
            if j >= len(s) or s[j] != c:
                raise bad
            i += 1
            j += 1
            continue
        if i + 1 >= n:
            raise ValueError("stray % in format " + repr(fmt))
        k = fmt[i + 1]
        i += 2
        if k == "%":
            if j >= len(s) or s[j] != "%":
                raise bad
            j += 1
        elif k == "Y":
            r = _take_num(s, j, 0, 9999, 4, 4)
            if r[0] < 0:
                raise bad
            year = r[0]
            j = r[1]
        elif k == "y":
            r = _take_num(s, j, 0, 99, 2, 2)
            if r[0] < 0:
                raise bad
            year = 2000 + r[0] if r[0] < 69 else 1900 + r[0]
            j = r[1]
        elif k == "m":
            r = _take_num(s, j, 1, 12, 2)
            if r[0] < 0:
                raise bad
            month = r[0]
            j = r[1]
        elif k == "d":
            r = _take_num(s, j, 1, 31, 2, 1, True)
            if r[0] < 0:
                raise bad
            day = r[0]
            j = r[1]
        elif k == "H":
            r = _take_num(s, j, 0, 23, 2)
            if r[0] < 0:
                raise bad
            hour = r[0]
            j = r[1]
        elif k == "I":
            r = _take_num(s, j, 1, 12, 2)
            if r[0] < 0:
                raise bad
            h12 = r[0]
            j = r[1]
        elif k == "M":
            r = _take_num(s, j, 0, 59, 2)
            if r[0] < 0:
                raise bad
            minute = r[0]
            j = r[1]
        elif k == "S":
            r = _take_num(s, j, 0, 61, 2)
            if r[0] < 0:
                raise bad
            second = r[0]
            j = r[1]
        elif k == "f":
            r = _take_num(s, j, 0, 999999, 6)
            if r[0] < 0:
                raise bad
            digits = r[1] - j
            frac = s[j:r[1]]
            while len(frac) < 6:
                frac += "0"
            us = int(frac)
            j = r[1]
        elif k == "j":
            r = _take_num(s, j, 1, 366, 3)
            if r[0] < 0:
                raise bad
            julian = r[0]
            j = r[1]
        elif k == "p":
            low = s[j:j + 2].lower()
            if low == "am":
                pm = 0
            elif low == "pm":
                pm = 1
            else:
                raise bad
            j += 2
        elif k == "a" or k == "A":
            r = _take_name(s, j, _DAY_NAMES, k == "a")
            if r[0] < 0:
                raise bad
            j = r[1]
        elif k == "b" or k == "B" or k == "h":
            r = _take_name(s, j, _MONTH_NAMES, k == "b" or k == "h")
            if r[0] < 0:
                raise bad
            month = r[0]
            j = r[1]
        elif k == "w":
            if j >= len(s) or not s[j].isdigit() or int(s[j]) > 6:
                raise bad
            j += 1
        elif k == "z":
            if j < len(s) and (s[j] == "Z" or s[j] == "z"):
                tz = UTC
                j += 1
            else:
                if j >= len(s) or (s[j] != "+" and s[j] != "-"):
                    raise bad
                sign = -1 if s[j] == "-" else 1
                j += 1
                d4 = ""
                while j < len(s) and (s[j].isdigit() or s[j] == ":") and len(d4) < 6:
                    if s[j] != ":":
                        d4 += s[j]
                    j += 1
                if len(d4) != 4 and len(d4) != 6:
                    raise bad
                secs = int(d4[0:2]) * 3600 + int(d4[2:4]) * 60
                if len(d4) == 6:
                    secs += int(d4[4:6])
                off = timedelta(seconds=sign * secs)
                tz = UTC if secs == 0 else timezone(off)
        elif k == "Z":
            start = j
            while j < len(s) and s[j].isalpha():
                j += 1
            if j == start:
                raise bad
        else:
            raise ValueError("'" + k + "' is a bad directive in format " + repr(fmt))
    if j != len(s):
        raise ValueError("unconverted data remains: " + s[j:])
    if h12 >= 0:
        hour = h12 % 12
        if pm == 1:
            hour += 12
    if julian >= 0:
        ordinal = _ymd2ord(year, 1, 1) + julian - 1
        ymd = _ord2ymd(ordinal)
        month = ymd[1]
        day = ymd[2]
    return (year, month, day, hour, minute, second, us, tz)


def _divide_and_round(a, b):
    """a / b rounded half-even, for integers (b != 0)."""
    q, r = divmod(a, b)
    r = r * 2
    greater_than_half = r > b if b > 0 else r < b
    if greater_than_half or (r == b and q % 2 == 1):
        q += 1
    return q


def _to_us(value, unit):
    """`value` units of `unit` microseconds, as an integer number of microseconds."""
    if isinstance(value, bool) or isinstance(value, int):
        return value * unit
    if isinstance(value, float):
        num, den = value.as_integer_ratio()
        return _divide_and_round(num * unit, den)
    raise TypeError("unsupported type for timedelta component: " + type(value).__name__)


class timedelta:
    """A duration: days, seconds (0..86399) and microseconds (0..999999)."""

    def __init__(self, days=0, seconds=0, microseconds=0, milliseconds=0, minutes=0, hours=0, weeks=0):
        us = _to_us(days, 86400000000) + _to_us(seconds, 1000000) + _to_us(microseconds, 1)
        us += _to_us(milliseconds, 1000) + _to_us(minutes, 60000000) + _to_us(hours, 3600000000) + _to_us(weeks, 604800000000)
        d = us // 86400000000
        if d > 999999999 or d < -999999999:
            raise OverflowError("days=" + str(d) + "; must have magnitude <= 999999999")
        self.days = d
        rest = us - d * 86400000000
        self.seconds = rest // 1000000
        self.microseconds = rest - self.seconds * 1000000

    def total_seconds(self):
        return self._us() / 1000000

    def _us(self):
        return (self.days * 86400 + self.seconds) * 1000000 + self.microseconds

    def __add__(self, other):
        if not isinstance(other, timedelta):
            raise TypeError("unsupported operand type(s) for +: 'datetime.timedelta' and " + _tname(other))
        return timedelta(microseconds=self._us() + other._us())

    def __radd__(self, other):
        return self.__add__(other)

    def __sub__(self, other):
        if not isinstance(other, timedelta):
            raise TypeError("unsupported operand type(s) for -: 'datetime.timedelta' and " + _tname(other))
        return timedelta(microseconds=self._us() - other._us())

    def __neg__(self):
        return timedelta(microseconds=-self._us())

    def __pos__(self):
        return self

    def __abs__(self):
        return timedelta(microseconds=abs(self._us()))

    def __mul__(self, k):
        if isinstance(k, bool) or isinstance(k, int):
            return timedelta(microseconds=self._us() * k)
        if isinstance(k, float):
            num, den = k.as_integer_ratio()
            return timedelta(microseconds=_divide_and_round(self._us() * num, den))
        raise TypeError("unsupported operand type(s) for *: 'datetime.timedelta' and " + _tname(k))

    def __rmul__(self, k):
        return self.__mul__(k)

    def __truediv__(self, other):
        if isinstance(other, timedelta):
            if other._us() == 0:
                raise ZeroDivisionError("division by zero")
            return self._us() / other._us()
        if isinstance(other, bool) or isinstance(other, int):
            if other == 0:
                raise ZeroDivisionError("division by zero")
            return timedelta(microseconds=_divide_and_round(self._us(), other))
        if isinstance(other, float):
            if other == 0.0:
                raise ZeroDivisionError("division by zero")
            num, den = other.as_integer_ratio()
            return timedelta(microseconds=_divide_and_round(self._us() * den, num))
        raise TypeError("unsupported operand type(s) for /: 'datetime.timedelta' and " + _tname(other))

    def __floordiv__(self, other):
        if isinstance(other, timedelta):
            if other._us() == 0:
                raise ZeroDivisionError("division by zero")
            return self._us() // other._us()
        if isinstance(other, bool) or isinstance(other, int):
            if other == 0:
                raise ZeroDivisionError("division by zero")
            return timedelta(microseconds=self._us() // other)
        raise TypeError("unsupported operand type(s) for //: 'datetime.timedelta' and " + _tname(other))

    def __mod__(self, other):
        if not isinstance(other, timedelta):
            raise TypeError("unsupported operand type(s) for %: 'datetime.timedelta' and " + _tname(other))
        if other._us() == 0:
            raise ZeroDivisionError("division by zero")
        return timedelta(microseconds=self._us() % other._us())

    def __divmod__(self, other):
        if not isinstance(other, timedelta):
            raise TypeError("unsupported operand type(s) for divmod(): 'datetime.timedelta' and " + _tname(other))
        if other._us() == 0:
            raise ZeroDivisionError("division by zero")
        q, r = divmod(self._us(), other._us())
        return (q, timedelta(microseconds=r))

    def __eq__(self, other):
        if not isinstance(other, timedelta):
            return False
        return self._us() == other._us()

    def __lt__(self, other):
        if not isinstance(other, timedelta):
            raise TypeError("'<' not supported between instances of 'datetime.timedelta' and " + _tname(other))
        return self._us() < other._us()

    def __le__(self, other):
        if not isinstance(other, timedelta):
            raise TypeError("'<=' not supported between instances of 'datetime.timedelta' and " + _tname(other))
        return self._us() <= other._us()

    def __gt__(self, other):
        if not isinstance(other, timedelta):
            raise TypeError("'>' not supported between instances of 'datetime.timedelta' and " + _tname(other))
        return self._us() > other._us()

    def __ge__(self, other):
        if not isinstance(other, timedelta):
            raise TypeError("'>=' not supported between instances of 'datetime.timedelta' and " + _tname(other))
        return self._us() >= other._us()

    def __hash__(self):
        return hash(self._us())

    def __bool__(self):
        return self._us() != 0

    def __str__(self):
        mm = self.seconds // 60
        ss = self.seconds % 60
        hh = mm // 60
        mm = mm % 60
        s = str(hh) + ":" + _pad(mm, 2) + ":" + _pad(ss, 2)
        if self.days != 0:
            plural = "" if abs(self.days) == 1 else "s"
            s = str(self.days) + " day" + plural + ", " + s
        if self.microseconds != 0:
            s += "." + _pad(self.microseconds, 6)
        return s

    def __repr__(self):
        parts = []
        if self.days != 0:
            parts.append("days=" + str(self.days))
        if self.seconds != 0:
            parts.append("seconds=" + str(self.seconds))
        if self.microseconds != 0:
            parts.append("microseconds=" + str(self.microseconds))
        if len(parts) == 0:
            return "datetime.timedelta(0)"
        return "datetime.timedelta(" + ", ".join(parts) + ")"


def _fmt_offset(off, sep):
    """`+HH<sep>MM`, plus `<sep>SS` and `.ffffff` when they are not zero."""
    us = off._us()
    sign = "+"
    if us < 0:
        sign = "-"
        us = -us
    secs = us // 1000000
    frac = us % 1000000
    hh = secs // 3600
    mm = (secs // 60) % 60
    ss = secs % 60
    out = sign + _pad(hh, 2) + sep + _pad(mm, 2)
    if ss != 0 or frac != 0:
        out += sep + _pad(ss, 2)
        if frac != 0:
            out += "." + _pad(frac, 6)
    return out


def _zfields(dt):
    """The `%z` and `%Z` texts of an aware `datetime` (empty when naive)."""
    if dt.tzinfo is None:
        return ("", "")
    off = dt.utcoffset()
    zoff = ""
    if off is not None:
        zoff = _fmt_offset(off, "")
    name = dt.tzinfo.tzname(dt)
    if name is None:
        name = ""
    return (zoff, name)


class tzinfo:
    """Abstract base class for time zone information.

    A subclass provides `utcoffset(dt)`, `dst(dt)` and `tzname(dt)`; the
    default `fromutc` converts a UTC time to local time with them.
    """

    def tzname(self, dt):
        raise NotImplementedError("a tzinfo subclass must implement tzname()")

    def utcoffset(self, dt):
        raise NotImplementedError("a tzinfo subclass must implement utcoffset()")

    def dst(self, dt):
        raise NotImplementedError("a tzinfo subclass must implement dst()")

    def fromutc(self, dt):
        if dt.tzinfo is not self:
            raise ValueError("dt.tzinfo is not self")
        dtoff = dt.utcoffset()
        if dtoff is None:
            raise ValueError("fromutc() requires a non-None utcoffset() result")
        dtdst = dt.dst()
        if dtdst is None:
            raise ValueError("fromutc() requires a non-None dst() result")
        delta = dtoff - dtdst
        if delta:
            dt = dt + delta
            dtdst = dt.dst()
            if dtdst is None:
                raise ValueError("fromutc(): dt.dst gave inconsistent results; cannot convert")
        return dt + dtdst


_tzinfo_class = tzinfo
_DAY_US = 86400000000


class timezone(tzinfo):
    """A fixed offset from UTC, optionally with a name."""

    def __init__(self, offset, name=None):
        if not isinstance(offset, timedelta):
            raise TypeError("timezone() argument 1 must be datetime.timedelta, not " + type(offset).__name__)
        if name is not None and not isinstance(name, str):
            raise TypeError("timezone() argument 2 must be str, not " + type(name).__name__)
        us = offset._us()
        if us <= -_DAY_US or us >= _DAY_US:
            raise ValueError("offset must be a timedelta strictly between -timedelta(hours=24) and timedelta(hours=24), not " + repr(offset))
        self._offset = offset
        self._has_name = name is not None
        self._name = ""
        if name is not None:
            self._name = name
        self._is_utc = False

    def utcoffset(self, dt):
        return self._offset

    def dst(self, dt):
        return None

    def tzname(self, dt):
        if self._has_name:
            return self._name
        if self._offset._us() == 0:
            return "UTC"
        return "UTC" + _fmt_offset(self._offset, ":")

    def fromutc(self, dt):
        if dt.tzinfo != self:
            raise ValueError("fromutc: dt.tzinfo is not self")
        return dt + self._offset

    def __eq__(self, other):
        if isinstance(other, timezone):
            return self._offset._us() == other._offset._us()
        return NotImplemented

    def __hash__(self):
        return hash(self._offset)

    def __repr__(self):
        if self._is_utc:
            return "datetime.timezone.utc"
        if not self._has_name:
            return "datetime.timezone(" + repr(self._offset) + ")"
        return "datetime.timezone(" + repr(self._offset) + ", " + repr(self._name) + ")"

    def __str__(self):
        return self.tzname(None)


UTC = timezone(timedelta(0))
UTC._is_utc = True
timezone.utc = UTC
timezone.min = timezone(timedelta(hours=-23, minutes=-59))
timezone.max = timezone(timedelta(hours=23, minutes=59))


def _check_tzinfo(tz):
    if tz is not None and not isinstance(tz, _tzinfo_class):
        raise TypeError("tzinfo argument must be None or of a tzinfo subclass, not type '" + type(tz).__name__ + "'")


def _parse_offset(text, whole):
    """The `timedelta` of an ISO offset (`Z`, `+HH`, `+HH:MM`, `+HHMM`,
    with optional seconds and fraction)."""
    if text == "Z":
        return timedelta(0)
    sign = 1
    if text[0] == "-":
        sign = -1
    elif text[0] != "+":
        raise ValueError("Invalid isoformat string: " + repr(whole))
    body = text[1:].replace(":", "")
    frac = 0
    dot = body.find(".")
    if dot >= 0:
        digits = body[dot + 1:]
        body = body[:dot]
        while len(digits) < 6:
            digits += "0"
        frac = int(digits[:6])
    if len(body) not in (2, 4, 6) or not body.isdigit():
        raise ValueError("Invalid isoformat string: " + repr(whole))
    hh = int(body[0:2])
    mm = int(body[2:4]) if len(body) >= 4 else 0
    ss = int(body[4:6]) if len(body) >= 6 else 0
    return timedelta(hours=sign * hh, minutes=sign * mm, seconds=sign * ss, microseconds=sign * frac)


class date:
    """A calendar date (year, month, day)."""

    def __init__(self, year, month, day):
        _check_date(year, month, day)
        self.year = year
        self.month = month
        self.day = day

    @classmethod
    def today(cls):
        t = _time.localtime(_time.time())
        return date(t.tm_year, t.tm_mon, t.tm_mday)

    @classmethod
    def fromordinal(cls, n):
        if n < 1:
            raise ValueError("ordinal must be >= 1")
        y, m, d = _ord2ymd(n)
        return date(y, m, d)

    @classmethod
    def fromtimestamp(cls, ts):
        t = _time.localtime(ts)
        return date(t.tm_year, t.tm_mon, t.tm_mday)

    @classmethod
    def fromisoformat(cls, s):
        if not isinstance(s, str):
            raise TypeError("fromisoformat: argument must be str")
        bad = ValueError("Invalid isoformat string: " + repr(s))
        if len(s) == 10 and s[4] == "-" and s[7] == "-":
            digits = s[0:4] + s[5:7] + s[8:10]
            if not digits.isdigit():
                raise bad
            return date(int(s[0:4]), int(s[5:7]), int(s[8:10]))
        if len(s) == 8 and s.isdigit():
            return date(int(s[0:4]), int(s[4:6]), int(s[6:8]))
        # ISO week dates: YYYY-Www[-D], YYYYWww[D]
        pos = -1
        dashed = False
        if len(s) >= 8 and s[4] == "-" and s[5] == "W":
            pos = 6
            dashed = True
        elif len(s) >= 7 and s[4] == "W":
            pos = 5
        if pos > 0 and s[0:4].isdigit() and s[pos:pos + 2].isdigit():
            year = int(s[0:4])
            week = int(s[pos:pos + 2])
            rest = s[pos + 2:]
            dd = 1
            if rest != "":
                if dashed:
                    if len(rest) != 2 or rest[0] != "-" or not rest[1].isdigit():
                        raise bad
                    dd = int(rest[1])
                else:
                    if len(rest) != 1 or not rest[0].isdigit():
                        raise bad
                    dd = int(rest[0])
            return date.fromisocalendar(year, week, dd)
        raise bad

    @classmethod
    def fromisocalendar(cls, year, week, day):
        if year < MINYEAR or year > MAXYEAR:
            raise ValueError("year must be in 1..9999, not " + str(year))
        if week < 1 or week > 53:
            raise ValueError("Invalid week: " + str(week))
        if day < 1 or day > 7:
            raise ValueError("Invalid weekday: " + str(day) + " (range is [1, 7])")
        n = _iso_week1_monday(year) + (week - 1) * 7 + (day - 1)
        if week == 53 and n >= _iso_week1_monday(year + 1):
            raise ValueError("Invalid week: " + str(week))
        return date.fromordinal(n)

    def toordinal(self):
        return _ymd2ord(self.year, self.month, self.day)

    def weekday(self):
        return (self.toordinal() + 6) % 7

    def isoweekday(self):
        return self.weekday() + 1

    def isocalendar(self):
        year = self.year
        week1 = _iso_week1_monday(year)
        today = self.toordinal()
        week = (today - week1) // 7
        if week < 0:
            year -= 1
            week = (today - _iso_week1_monday(year)) // 7
        elif week >= 52:
            if today >= _iso_week1_monday(year + 1):
                year += 1
                week = 0
        return IsoCalendarDate(year, week + 1, self.isoweekday())

    def replace(self, year=None, month=None, day=None):
        y = self.year if year is None else year
        m = self.month if month is None else month
        d = self.day if day is None else day
        return date(y, m, d)

    def isoformat(self):
        return _pad(self.year, 4) + "-" + _pad(self.month, 2) + "-" + _pad(self.day, 2)

    def strftime(self, fmt):
        return _format(fmt, self.year, self.month, self.day, 0, 0, 0, 0)

    def ctime(self):
        return self.strftime("%a %b %e 00:00:00 %Y")

    def timetuple(self):
        # (tm_isdst is 0 here; CPython gives -1: the runtime's struct_time cannot be built by hand)
        return _time.gmtime((self.toordinal() - 719163) * 86400)

    def __add__(self, other):
        if not isinstance(other, timedelta):
            raise TypeError("unsupported operand type(s) for +: 'datetime.date' and " + _tname(other))
        return self._plus_days(other.days)

    def __radd__(self, other):
        return self.__add__(other)

    def _plus_days(self, days):
        n = self.toordinal() + days
        if n < 1 or n > 3652059:
            raise OverflowError("date value out of range")
        return date.fromordinal(n)

    def __sub__(self, other):
        if isinstance(other, timedelta):
            return self._plus_days(-other.days)
        if isinstance(other, date) and not isinstance(other, datetime):
            return timedelta(days=self.toordinal() - other.toordinal())
        raise TypeError("unsupported operand type(s) for -: 'datetime.date' and " + _tname(other))

    def _key(self):
        return (self.year, self.month, self.day)

    def _is_plain_date(self, other):
        return isinstance(other, date) and not isinstance(other, datetime)

    def __eq__(self, other):
        if not self._is_plain_date(other):
            return False
        return self._key() == other._key()

    def __ne__(self, other):
        if not self._is_plain_date(other):
            return True
        return self._key() != other._key()

    def __lt__(self, other):
        if not self._is_plain_date(other):
            raise TypeError("'<' not supported between instances of 'datetime.date' and " + _tname(other))
        return self._key() < other._key()

    def __le__(self, other):
        if not self._is_plain_date(other):
            raise TypeError("'<=' not supported between instances of 'datetime.date' and " + _tname(other))
        return self._key() <= other._key()

    def __gt__(self, other):
        if not self._is_plain_date(other):
            raise TypeError("'>' not supported between instances of 'datetime.date' and " + _tname(other))
        return self._key() > other._key()

    def __ge__(self, other):
        if not self._is_plain_date(other):
            raise TypeError("'>=' not supported between instances of 'datetime.date' and " + _tname(other))
        return self._key() >= other._key()

    def __hash__(self):
        return hash(self._key())

    def __str__(self):
        return self.isoformat()

    def __format__(self, fmt):
        if fmt == "":
            return str(self)
        return self.strftime(fmt)

    def __repr__(self):
        return "datetime.date(" + str(self.year) + ", " + str(self.month) + ", " + str(self.day) + ")"


def _iso_week1_monday(year):
    first = _ymd2ord(year, 1, 1)
    first_wd = (first + 6) % 7
    monday = first - first_wd
    if first_wd > 3:
        monday += 7
    return monday


class time:
    """A time of day (hour, minute, second, microsecond)."""

    def __init__(self, hour=0, minute=0, second=0, microsecond=0, tzinfo=None, *, fold=0):
        _check_time(hour, minute, second, microsecond)
        _check_tzinfo(tzinfo)
        self.hour = hour
        self.minute = minute
        self.second = second
        self.microsecond = microsecond
        self.tzinfo: Any = tzinfo
        self.fold = fold

    @classmethod
    def fromisoformat(cls, text):
        if not isinstance(text, str):
            raise TypeError("fromisoformat: argument must be str")
        s = text
        if len(s) > 0 and s[0] == "T":
            s = s[1:]
        tz = None
        cut = -1
        for k in range(1, len(s)):
            if s[k] == "+" or s[k] == "-" or s[k] == "Z":
                cut = k
                break
        if cut >= 0:
            off = _parse_offset(s[cut:], text)
            s = s[:cut]
            tz = UTC if off._us() == 0 else timezone(off)
        frac = ""
        dot = s.find(".")
        if dot < 0:
            dot = s.find(",")
        if dot >= 0:
            frac = s[dot + 1:]
            s = s[:dot]
            if len(frac) == 0 or not frac.isdigit():
                raise ValueError("Invalid isoformat string: " + repr(text))
        digits = s.replace(":", "")
        if not digits.isdigit() or (len(digits) != 2 and len(digits) != 4 and len(digits) != 6):
            raise ValueError("Invalid isoformat string: " + repr(text))
        if ":" in s and len(s) != {2: 2, 4: 5, 6: 8}[len(digits)]:
            raise ValueError("Invalid isoformat string: " + repr(text))
        h = int(digits[0:2])
        mi = int(digits[2:4]) if len(digits) >= 4 else 0
        sec = int(digits[4:6]) if len(digits) == 6 else 0
        while len(frac) < 6:
            frac += "0"
        us = int(frac[:6])
        return time(h, mi, sec, us, tz)

    def utcoffset(self):
        if self.tzinfo is None:
            return None
        return self.tzinfo.utcoffset(None)

    def dst(self):
        if self.tzinfo is None:
            return None
        return self.tzinfo.dst(None)

    def tzname(self):
        if self.tzinfo is None:
            return None
        return self.tzinfo.tzname(None)

    def isoformat(self, timespec="auto"):
        s = _iso_time(self.hour, self.minute, self.second, self.microsecond, timespec)
        off = self.utcoffset()
        if off is not None:
            s += _fmt_offset(off, ":")
        return s

    def strftime(self, fmt):
        zoff = ""
        zname = ""
        if self.tzinfo is not None:
            off = self.utcoffset()
            if off is not None:
                zoff = _fmt_offset(off, "")
            name = self.tzinfo.tzname(None)
            if name is not None:
                zname = name
        return _format(fmt, 1900, 1, 1, self.hour, self.minute, self.second, self.microsecond, zoff, zname)

    def replace(self, hour=None, minute=None, second=None, microsecond=None, tzinfo=True, *, fold=None):
        if isinstance(tzinfo, bool):
            return time(self.hour if hour is None else hour, self.minute if minute is None else minute,
                        self.second if second is None else second, self.microsecond if microsecond is None else microsecond,
                        self.tzinfo, fold=self.fold if fold is None else fold)
        return time(self.hour if hour is None else hour, self.minute if minute is None else minute,
                    self.second if second is None else second, self.microsecond if microsecond is None else microsecond,
                    tzinfo, fold=self.fold if fold is None else fold)

    def _key(self):
        return (self.hour, self.minute, self.second, self.microsecond)

    def _us_of_day(self):
        return ((self.hour * 60 + self.minute) * 60 + self.second) * 1000000 + self.microsecond

    def _cmp_keys(self, other, op):
        """Microseconds of both (UTC-based when both are aware); TypeError if only one is aware."""
        a = self.utcoffset()
        b = other.utcoffset()
        if a is None and b is None:
            return (self._us_of_day(), other._us_of_day())
        if a is None or b is None:
            raise TypeError("can't compare offset-naive and offset-aware times")
        return (self._us_of_day() - a._us(), other._us_of_day() - b._us())

    def __eq__(self, other):
        if not isinstance(other, time):
            return False
        if (self.utcoffset() is None) != (other.utcoffset() is None):
            return False
        k = self._cmp_keys(other, "==")
        return k[0] == k[1]

    def __ne__(self, other):
        if not isinstance(other, time):
            return True
        if (self.utcoffset() is None) != (other.utcoffset() is None):
            return True
        k = self._cmp_keys(other, "==")
        return k[0] != k[1]

    def __lt__(self, other):
        if not isinstance(other, time):
            raise TypeError("'<' not supported between instances of 'datetime.time' and " + _tname(other))
        k = self._cmp_keys(other, "<")
        return k[0] < k[1]

    def __le__(self, other):
        if not isinstance(other, time):
            raise TypeError("'<=' not supported between instances of 'datetime.time' and " + _tname(other))
        k = self._cmp_keys(other, "<=")
        return k[0] <= k[1]

    def __gt__(self, other):
        if not isinstance(other, time):
            raise TypeError("'>' not supported between instances of 'datetime.time' and " + _tname(other))
        k = self._cmp_keys(other, ">")
        return k[0] > k[1]

    def __ge__(self, other):
        if not isinstance(other, time):
            raise TypeError("'>=' not supported between instances of 'datetime.time' and " + _tname(other))
        k = self._cmp_keys(other, ">=")
        return k[0] >= k[1]

    def __hash__(self):
        off = self.utcoffset()
        if off is None:
            return hash(self._us_of_day())
        return hash(self._us_of_day() - off._us())

    def __str__(self):
        return self.isoformat()

    def __format__(self, fmt):
        if fmt == "":
            return str(self)
        return self.strftime(fmt)

    def __repr__(self):
        s = "datetime.time(" + str(self.hour) + ", " + str(self.minute)
        if self.second != 0 or self.microsecond != 0:
            s += ", " + str(self.second)
        if self.microsecond != 0:
            s += ", " + str(self.microsecond)
        if self.tzinfo is not None:
            s += ", tzinfo=" + repr(self.tzinfo)
        if self.fold:
            s += ", fold=1"
        return s + ")"


class datetime(date):
    """A date and a time of day."""

    def __init__(self, year, month, day, hour=0, minute=0, second=0, microsecond=0, tzinfo=None, *, fold=0):
        _check_date(year, month, day)
        _check_time(hour, minute, second, microsecond)
        _check_tzinfo(tzinfo)
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
        self.microsecond = microsecond
        self.tzinfo: Any = tzinfo
        self.fold = fold

    @classmethod
    def fromtimestamp(cls, ts, tz=None):
        _check_tzinfo(tz)
        if tz is not None:
            return tz.fromutc(datetime.utcfromtimestamp(ts).replace(tzinfo=tz))
        whole = int(ts // 1)
        us = round((ts - whole) * 1000000)
        if us >= 1000000:
            whole += 1
            us -= 1000000
        t = _time.localtime(whole)
        return datetime(t.tm_year, t.tm_mon, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec, us)

    @classmethod
    def utcfromtimestamp(cls, ts):
        whole = int(ts // 1)
        us = round((ts - whole) * 1000000)
        if us >= 1000000:
            whole += 1
            us -= 1000000
        t = _time.gmtime(whole)
        return datetime(t.tm_year, t.tm_mon, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec, us)

    @classmethod
    def now(cls, tz=None):
        return datetime.fromtimestamp(_time.time(), tz)

    @classmethod
    def today(cls):
        return datetime.fromtimestamp(_time.time())

    @classmethod
    def utcnow(cls):
        return datetime.utcfromtimestamp(_time.time())

    @classmethod
    def combine(cls, d, t, tzinfo=True):
        tz = t.tzinfo if isinstance(tzinfo, bool) else tzinfo
        return datetime(d.year, d.month, d.day, t.hour, t.minute, t.second, t.microsecond, tz, fold=t.fold)

    @classmethod
    def fromisoformat(cls, text):
        if len(text) < 10:
            raise ValueError("Invalid isoformat string: " + repr(text))
        s = text
        tz = None
        cut = -1
        for k in range(11, len(s)):
            if s[k] == "+" or s[k] == "-" or s[k] == "Z":
                cut = k
                break
        if cut >= 0:
            off = _parse_offset(s[cut:], text)
            s = s[:cut]
            if off._us() == 0:
                tz = UTC
            else:
                tz = timezone(off)
        y = int(s[0:4])
        mo = int(s[5:7])
        d = int(s[8:10])
        h = 0
        mi = 0
        sec = 0
        us = 0
        if len(s) >= 16:
            h = int(s[11:13])
            mi = int(s[14:16])
        if len(s) >= 19:
            sec = int(s[17:19])
        if len(s) > 20 and s[19] == ".":
            frac = s[20:]
            while len(frac) < 6:
                frac += "0"
            us = int(frac[:6])
        return datetime(y, mo, d, h, mi, sec, us, tz)

    @classmethod
    def strptime(cls, s, fmt):
        if not isinstance(s, str):
            raise TypeError("strptime() argument 1 must be str, not " + type(s).__name__)
        v = _strptime_parse(s, fmt)
        return datetime(v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7])

    def date(self):
        return date(self.year, self.month, self.day)

    def time(self):
        return time(self.hour, self.minute, self.second, self.microsecond, fold=self.fold)

    def timetz(self):
        return time(self.hour, self.minute, self.second, self.microsecond, self.tzinfo, fold=self.fold)

    def utcoffset(self):
        if self.tzinfo is None:
            return None
        return self.tzinfo.utcoffset(self)

    def dst(self):
        if self.tzinfo is None:
            return None
        return self.tzinfo.dst(self)

    def tzname(self):
        if self.tzinfo is None:
            return None
        return self.tzinfo.tzname(self)

    def _local_timezone(self):
        """The system's fixed offset and zone name at this moment."""
        lt = _time.localtime(int(self.timestamp() // 1))
        return timezone(timedelta(seconds=lt.tm_gmtoff), _time.strftime("%Z", lt))

    def astimezone(self, tz=None):
        """The same instant expressed in `tz` (the local time zone by default)."""
        if tz is None:
            tz = self._local_timezone()
        elif not isinstance(tz, _tzinfo_class):
            raise TypeError("tzinfo argument must be None or of a tzinfo subclass, not type '" + type(tz).__name__ + "'")
        if self.tzinfo is tz:
            return self
        off = self.utcoffset()
        if off is None:
            off = self._local_timezone().utcoffset(None)
        utc = datetime._from_us(self._us() - off._us(), tz)
        return tz.fromutc(utc)

    def toordinal(self):
        return _ymd2ord(self.year, self.month, self.day)

    def weekday(self):
        return (self.toordinal() + 6) % 7

    def isoweekday(self):
        return self.weekday() + 1

    def timetuple(self):
        # (tm_isdst is 0 here; CPython gives -1 for a naive value)
        return _time.gmtime((self.toordinal() - 719163) * 86400 + self.hour * 3600 + self.minute * 60 + self.second)

    def timestamp(self):
        off = self.utcoffset()
        if off is not None:
            return (self._us() - off._us() - _EPOCH_US) / 1000000
        return _time._mktime6(self.year, self.month, self.day, self.hour, self.minute, self.second) + self.microsecond / 1000000

    def replace(self, year=None, month=None, day=None, hour=None, minute=None, second=None, microsecond=None, tzinfo=True, *, fold=None):
        if isinstance(tzinfo, bool):
            return datetime(self.year if year is None else year, self.month if month is None else month,
                            self.day if day is None else day, self.hour if hour is None else hour,
                            self.minute if minute is None else minute, self.second if second is None else second,
                            self.microsecond if microsecond is None else microsecond,
                            self.tzinfo, fold=self.fold if fold is None else fold)
        return datetime(self.year if year is None else year, self.month if month is None else month,
                        self.day if day is None else day, self.hour if hour is None else hour,
                        self.minute if minute is None else minute, self.second if second is None else second,
                        self.microsecond if microsecond is None else microsecond,
                        tzinfo, fold=self.fold if fold is None else fold)

    def isoformat(self, sep="T", timespec="auto"):
        s = date(self.year, self.month, self.day).isoformat() + sep + _iso_time(self.hour, self.minute, self.second, self.microsecond, timespec)
        off = self.utcoffset()
        if off is not None:
            s += _fmt_offset(off, ":")
        return s

    def strftime(self, fmt):
        z = _zfields(self)
        return _format(fmt, self.year, self.month, self.day, self.hour, self.minute, self.second, self.microsecond, z[0], z[1])

    def ctime(self):
        return self.strftime("%a %b %e %H:%M:%S %Y")

    def _us(self):
        return ((self.toordinal() * 86400 + self.hour * 3600 + self.minute * 60 + self.second) * 1000000) + self.microsecond

    @classmethod
    def _from_us(cls, us, tz=None):
        days = us // 86400000000
        if days < 1 or days > 3652059:
            raise OverflowError("date value out of range")
        rest = us - days * 86400000000
        secs = rest // 1000000
        y, m, d = _ord2ymd(days)
        return datetime(y, m, d, secs // 3600, (secs // 60) % 60, secs % 60, rest - secs * 1000000, tz)

    def _utc_us(self):
        off = self.utcoffset()
        if off is None:
            return self._us()
        return self._us() - off._us()

    def _keys(self, other, op):
        """The two values to compare: local microseconds when both share a
        `tzinfo` (or are naive), UTC microseconds when both are aware."""
        if self.tzinfo is other.tzinfo:
            return (self._us(), other._us())
        a = self.utcoffset()
        b = other.utcoffset()
        if a is None and b is None:
            return (self._us(), other._us())
        if a is None or b is None:
            if op == "-":
                raise TypeError("can't subtract offset-naive and offset-aware datetimes")
            raise TypeError("can't compare offset-naive and offset-aware datetimes")
        return (self._us() - a._us(), other._us() - b._us())

    def __add__(self, other):
        if not isinstance(other, timedelta):
            raise TypeError("unsupported operand type(s) for +: 'datetime.datetime' and " + _tname(other))
        return datetime._from_us(self._us() + other._us(), self.tzinfo)

    def __radd__(self, other):
        return self.__add__(other)

    def __sub__(self, other):
        if isinstance(other, timedelta):
            return datetime._from_us(self._us() - other._us(), self.tzinfo)
        if not isinstance(other, datetime):
            raise TypeError("unsupported operand type(s) for -: 'datetime.datetime' and " + _tname(other))
        k = self._keys(other, "-")
        return timedelta(microseconds=k[0] - k[1])

    def __eq__(self, other):
        if not isinstance(other, datetime):
            return False
        if self.tzinfo is not other.tzinfo and (self.utcoffset() is None) != (other.utcoffset() is None):
            return False
        k = self._keys(other, "==")
        return k[0] == k[1]

    def __ne__(self, other):
        if not isinstance(other, datetime):
            return True
        if self.tzinfo is not other.tzinfo and (self.utcoffset() is None) != (other.utcoffset() is None):
            return True
        k = self._keys(other, "==")
        return k[0] != k[1]

    def __lt__(self, other):
        if not isinstance(other, datetime):
            raise TypeError("'<' not supported between instances of 'datetime.datetime' and " + _tname(other))
        k = self._keys(other, "<")
        return k[0] < k[1]

    def __le__(self, other):
        if not isinstance(other, datetime):
            raise TypeError("'<=' not supported between instances of 'datetime.datetime' and " + _tname(other))
        k = self._keys(other, "<=")
        return k[0] <= k[1]

    def __gt__(self, other):
        if not isinstance(other, datetime):
            raise TypeError("'>' not supported between instances of 'datetime.datetime' and " + _tname(other))
        k = self._keys(other, ">")
        return k[0] > k[1]

    def __ge__(self, other):
        if not isinstance(other, datetime):
            raise TypeError("'>=' not supported between instances of 'datetime.datetime' and " + _tname(other))
        k = self._keys(other, ">=")
        return k[0] >= k[1]

    def __hash__(self):
        return hash(self._utc_us())

    def __str__(self):
        return self.isoformat(" ")

    def __repr__(self):
        s = "datetime.datetime(" + str(self.year) + ", " + str(self.month) + ", " + str(self.day) + ", " + str(self.hour) + ", " + str(self.minute)
        if self.second != 0 or self.microsecond != 0:
            s += ", " + str(self.second)
        if self.microsecond != 0:
            s += ", " + str(self.microsecond)
        if self.fold:
            s += ", fold=1"
        if self.tzinfo is not None:
            s += ", tzinfo=" + repr(self.tzinfo)
        return s + ")"


_EPOCH_US = _ymd2ord(1970, 1, 1) * 86400000000

timedelta.min = timedelta(-999999999)
timedelta.max = timedelta(days=999999999, hours=23, minutes=59, seconds=59, microseconds=999999)
timedelta.resolution = timedelta(microseconds=1)
date.min = date(1, 1, 1)
date.max = date(9999, 12, 31)
date.resolution = timedelta(days=1)
time.min = time(0, 0, 0, 0)
time.max = time(23, 59, 59, 999999)
time.resolution = timedelta(microseconds=1)
datetime.min = datetime(1, 1, 1)
datetime.max = datetime(9999, 12, 31, 23, 59, 59, 999999)
datetime.resolution = timedelta(microseconds=1)
