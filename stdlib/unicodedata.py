"""unicodedata: the Unicode character database.

The same functions as CPython's module, over the database built into
Zython (`_zyunicode`). `normalize` implements the four Unicode normal
forms (NFC, NFD, NFKC, NFKD).
"""

import _zyunicode
import _ucd_3_2_0

unidata_version = "16.0.0"

__all__ = ["lookup", "name", "decimal", "digit", "numeric", "category",
           "bidirectional", "combining", "east_asian_width", "mirrored",
           "decomposition", "normalize", "is_normalized", "unidata_version",
           "ucd_3_2_0"]

_NO_DEFAULT = object()

# Hangul syllables are composed and decomposed arithmetically.
_S_BASE = 0xAC00
_L_BASE = 0x1100
_V_BASE = 0x1161
_T_BASE = 0x11A7
_L_COUNT = 19
_V_COUNT = 21
_T_COUNT = 28
_N_COUNT = _V_COUNT * _T_COUNT
_S_COUNT = _L_COUNT * _N_COUNT

_JAMO_L = ["G", "GG", "N", "D", "DD", "R", "M", "B", "BB", "S", "SS", "", "J",
           "JJ", "C", "K", "T", "P", "H"]
_JAMO_V = ["A", "AE", "YA", "YAE", "EO", "E", "YEO", "YE", "O", "WA", "WAE",
           "OE", "YO", "U", "WEO", "WE", "WI", "YU", "EU", "YI", "I"]
_JAMO_T = ["", "G", "GG", "GS", "N", "NJ", "NH", "D", "L", "LG", "LM", "LB",
           "LS", "LT", "LP", "LH", "M", "B", "BS", "S", "SS", "NG", "J", "C",
           "K", "T", "P", "H"]


def _cp(chr_, fname):
    if not isinstance(chr_, str):
        raise TypeError("%s() argument must be a unicode character, not %s"
                        % (fname, type(chr_).__name__))
    if len(chr_) != 1:
        raise TypeError("%s() argument must be a unicode character, not str"
                        % fname)
    return ord(chr_)


def lookup(name):
    """Look up a character by name."""
    if isinstance(name, bytes):
        name = name.decode("ascii")
    up = name.upper()
    if up.startswith("HANGUL SYLLABLE "):
        rest = up[16:]
        for li in range(_L_COUNT):
            for vi in range(_V_COUNT):
                for ti in range(_T_COUNT):
                    if _JAMO_L[li] + _JAMO_V[vi] + _JAMO_T[ti] == rest:
                        return chr(_S_BASE + (li * _V_COUNT + vi) * _T_COUNT + ti)
    cp = _zyunicode.lookup(name)
    if cp < 0:
        raise KeyError("undefined character name '%s'" % name)
    return chr(cp)


def name(chr, default=_NO_DEFAULT):
    """Returns the name assigned to the character chr as a string."""
    cp = _cp(chr, "name")
    s = ""
    if _S_BASE <= cp < _S_BASE + _S_COUNT:
        i = cp - _S_BASE
        s = ("HANGUL SYLLABLE " + _JAMO_L[i // _N_COUNT]
             + _JAMO_V[(i % _N_COUNT) // _T_COUNT] + _JAMO_T[i % _T_COUNT])
    else:
        s = _zyunicode.name(cp)
    if s == "":
        if default is _NO_DEFAULT:
            raise ValueError("no such name")
        return default
    return s


def decimal(chr, default=_NO_DEFAULT):
    """Converts a Unicode character into its equivalent decimal value."""
    v = _zyunicode.decimal(_cp(chr, "decimal"))
    if v < 0:
        if default is _NO_DEFAULT:
            raise ValueError("not a decimal")
        return default
    return v


def digit(chr, default=_NO_DEFAULT):
    """Converts a Unicode character into its equivalent digit value."""
    v = _zyunicode.digit(_cp(chr, "digit"))
    if v < 0:
        if default is _NO_DEFAULT:
            raise ValueError("not a digit")
        return default
    return v


def numeric(chr, default=_NO_DEFAULT):
    """Converts a Unicode character into its equivalent numeric value."""
    v = _zyunicode.numeric(_cp(chr, "numeric"))
    if v != v:
        if default is _NO_DEFAULT:
            raise ValueError("not a numeric character")
        return default
    return v


def category(chr):
    """Returns the general category assigned to the character chr as string."""
    return _zyunicode.category(_cp(chr, "category"))


def bidirectional(chr):
    """Returns the bidirectional class assigned to the character chr as string."""
    return _zyunicode.bidirectional(_cp(chr, "bidirectional"))


def combining(chr):
    """Returns the canonical combining class assigned to the character chr."""
    return _zyunicode.combining(_cp(chr, "combining"))


def east_asian_width(chr):
    """Returns the east asian width assigned to the character chr as string."""
    return _zyunicode.east_asian_width(_cp(chr, "east_asian_width"))


def mirrored(chr):
    """Returns the mirrored property assigned to the character chr as integer."""
    return _zyunicode.mirrored(_cp(chr, "mirrored"))


def decomposition(chr):
    """Returns the character decomposition mapping assigned to chr as string."""
    return _zyunicode.decomposition(_cp(chr, "decomposition"))


def _decompose(cp, compat, out, old):
    if _S_BASE <= cp < _S_BASE + _S_COUNT:
        i = cp - _S_BASE
        out.append(_L_BASE + i // _N_COUNT)
        out.append(_V_BASE + (i % _N_COUNT) // _T_COUNT)
        t = i % _T_COUNT
        if t:
            out.append(_T_BASE + t)
        return
    # Unicode 3.2.0 (`old`): the decompositions corrected since as they
    # were, and none for what it did not have yet.
    if old and cp in _ucd_3_2_0.NORMALIZATION:
        _decompose(_ucd_3_2_0.NORMALIZATION[cp], compat, out, old)
        return
    d = "" if old and _unassigned_3_2_0(cp) else _zyunicode.decomposition(cp)
    if d == "" or (d[0] == "<" and not compat):
        out.append(cp)
        return
    for part in d.split(" "):
        if part[0] != "<":
            _decompose(int(part, 16), compat, out, old)


def _nfd(s, compat, old):
    cps = []
    for ch in s:
        _decompose(ord(ch), compat, cps, old)
    # Canonical ordering: stable sort of each run of combining marks.
    i = 0
    n = len(cps)
    while i < n:
        if _zyunicode.combining(cps[i]) == 0:
            i += 1
            continue
        j = i
        while j < n and _zyunicode.combining(cps[j]) != 0:
            j += 1
        if j - i > 1:
            run = sorted(cps[i:j], key=_zyunicode.combining)
            cps[i:j] = run
        i = j
    return cps


def _compose(cps):
    if not cps:
        return cps
    out = [cps[0]]
    starter = 0 if _zyunicode.combining(cps[0]) == 0 else -1
    last_cc = -1 if starter == 0 else 256
    for cp in cps[1:]:
        cc = _zyunicode.combining(cp)
        if starter >= 0 and (last_cc < cc or last_cc == -1):
            s = out[starter]
            comp = -1
            if _L_BASE <= s < _L_BASE + _L_COUNT and _V_BASE <= cp < _V_BASE + _V_COUNT and last_cc == -1:
                comp = _S_BASE + ((s - _L_BASE) * _V_COUNT + (cp - _V_BASE)) * _T_COUNT
            elif (_S_BASE <= s < _S_BASE + _S_COUNT and (s - _S_BASE) % _T_COUNT == 0
                  and _T_BASE < cp < _T_BASE + _T_COUNT and last_cc == -1):
                comp = s + (cp - _T_BASE)
            else:
                comp = _zyunicode.compose(s, cp)
            if comp >= 0:
                out[starter] = comp
                continue
        if cc == 0:
            starter = len(out)
            last_cc = -1
        else:
            last_cc = cc
        out.append(cp)
    return out


def normalize(form, unistr):
    """Return the normal form 'form' for the Unicode string unistr."""
    return _normalize(form, unistr, False)


def _normalize(form, unistr, old):
    if not isinstance(form, str):
        raise TypeError("normalize() argument 1 must be str, not %s" % type(form).__name__)
    if not isinstance(unistr, str):
        raise TypeError("normalize() argument 2 must be str, not %s" % type(unistr).__name__)
    if form not in ("NFC", "NFD", "NFKC", "NFKD"):
        raise ValueError("invalid normalization form")
    if unistr.isascii():
        return unistr
    if form == "NFD":
        cps = _nfd(unistr, False, old)
    elif form == "NFKD":
        cps = _nfd(unistr, True, old)
    elif form == "NFC":
        cps = _compose(_nfd(unistr, False, old))
    else:
        cps = _compose(_nfd(unistr, True, old))
    return "".join([chr(c) for c in cps])


def is_normalized(form, unistr):
    """Return whether the Unicode string unistr is in the normal form 'form'."""
    return normalize(form, unistr) == unistr


def _unassigned_3_2_0(cp):
    """Whether cp is assigned now but was not in Unicode 3.2.0."""
    lo = 0
    hi = len(_ucd_3_2_0.UNASSIGNED_LO)
    while lo < hi:
        mid = (lo + hi) // 2
        if _ucd_3_2_0.UNASSIGNED_HI[mid] < cp:
            lo = mid + 1
        else:
            hi = mid
    return lo < len(_ucd_3_2_0.UNASSIGNED_LO) and _ucd_3_2_0.UNASSIGNED_LO[lo] <= cp


class UCD:
    """The Unicode 3.2.0 database (`unicodedata.ucd_3_2_0`), as CPython
    keeps it: the current one with what changed since undone. What 3.2.0
    did not have yet has no properties (category Cn) and no name; digit()
    and lookup() are the current ones, without aliases and named
    sequences."""

    def __init__(self, version):
        self.unidata_version = version

    def lookup(self, name_):
        ch = lookup(name_)
        key = name_.decode("ascii") if isinstance(name_, bytes) else name_
        if len(ch) != 1 or name(ch, "") != key.upper():
            raise KeyError("undefined character name '%s'" % key)
        return ch

    def name(self, chr, default=_NO_DEFAULT):
        if _unassigned_3_2_0(_cp(chr, "name")):
            if default is _NO_DEFAULT:
                raise ValueError("no such name")
            return default
        return name(chr, default)

    def decimal(self, chr, default=_NO_DEFAULT):
        cp = _cp(chr, "decimal")
        if _unassigned_3_2_0(cp) or (cp in _ucd_3_2_0.DECIMAL and _ucd_3_2_0.DECIMAL[cp] is None):
            if default is _NO_DEFAULT:
                raise ValueError("not a decimal")
            return default
        if cp in _ucd_3_2_0.DECIMAL:
            return _ucd_3_2_0.DECIMAL[cp]
        return decimal(chr, default)

    def digit(self, chr, default=_NO_DEFAULT):
        return digit(chr, default)

    def numeric(self, chr, default=_NO_DEFAULT):
        cp = _cp(chr, "numeric")
        if _unassigned_3_2_0(cp) or (cp in _ucd_3_2_0.NUMERIC and _ucd_3_2_0.NUMERIC[cp] is None):
            if default is _NO_DEFAULT:
                raise ValueError("not a numeric character")
            return default
        if cp in _ucd_3_2_0.NUMERIC:
            return _ucd_3_2_0.NUMERIC[cp]
        return numeric(chr, default)

    def category(self, chr):
        cp = _cp(chr, "category")
        if _unassigned_3_2_0(cp):
            return "Cn"
        return _ucd_3_2_0.CATEGORY.get(cp, _zyunicode.category(cp))

    def bidirectional(self, chr):
        cp = _cp(chr, "bidirectional")
        if _unassigned_3_2_0(cp):
            return ""
        return _ucd_3_2_0.BIDIRECTIONAL.get(cp, _zyunicode.bidirectional(cp))

    def combining(self, chr):
        cp = _cp(chr, "combining")
        return 0 if _unassigned_3_2_0(cp) else _zyunicode.combining(cp)

    def east_asian_width(self, chr):
        cp = _cp(chr, "east_asian_width")
        if _unassigned_3_2_0(cp):
            return "N"
        return _ucd_3_2_0.EAST_ASIAN_WIDTH.get(cp, _zyunicode.east_asian_width(cp))

    def mirrored(self, chr):
        cp = _cp(chr, "mirrored")
        if _unassigned_3_2_0(cp):
            return 0
        return _ucd_3_2_0.MIRRORED.get(cp, _zyunicode.mirrored(cp))

    def decomposition(self, chr):
        cp = _cp(chr, "decomposition")
        return "" if _unassigned_3_2_0(cp) else _zyunicode.decomposition(cp)

    def normalize(self, form, unistr):
        return _normalize(form, unistr, True)

    def is_normalized(self, form, unistr):
        return _normalize(form, unistr, True) == unistr


ucd_3_2_0 = UCD("3.2.0")
