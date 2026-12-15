"""Parts of `json` written in Python (the rest is native)."""
from json import _zy_dumps, _zy_loads, JSONDecodeError
import re as _re


def dumps(obj, *, skipkeys=False, ensure_ascii=True, check_circular=True,
          allow_nan=True, cls=None, indent=None, separators=None,
          default=None, sort_keys=False, **kw):
    """`obj` as a JSON string. With no hook (`cls`, `default`, `skipkeys`),
    the native encoder; else `JSONEncoder` (or `cls`), as CPython's."""
    if cls is None and default is None and not skipkeys and check_circular and not kw:
        return _zy_dumps(obj, indent=indent, separators=separators,
                         sort_keys=sort_keys, ensure_ascii=ensure_ascii,
                         allow_nan=allow_nan)
    if cls is None:
        cls = JSONEncoder
    return cls(skipkeys=skipkeys, ensure_ascii=ensure_ascii,
               check_circular=check_circular, allow_nan=allow_nan,
               indent=indent, separators=separators, default=default,
               sort_keys=sort_keys, **kw).encode(obj)


def dump(obj, fp, *, skipkeys=False, ensure_ascii=True, check_circular=True,
         allow_nan=True, cls=None, indent=None, separators=None,
         default=None, sort_keys=False, **kw):
    """`obj` as JSON, written to `fp`: any object with a `write` method."""
    fp.write(dumps(obj, skipkeys=skipkeys, ensure_ascii=ensure_ascii,
                   check_circular=check_circular, allow_nan=allow_nan,
                   cls=cls, indent=indent, separators=separators,
                   default=default, sort_keys=sort_keys, **kw))


class JSONEncoder:
    """CPython's `json.JSONEncoder` (in Python): `default(o)` gives what an
    object of no JSON type is encoded as."""
    item_separator = ', '
    key_separator = ': '

    def __init__(self, *, skipkeys=False, ensure_ascii=True,
                 check_circular=True, allow_nan=True, sort_keys=False,
                 indent=None, separators=None, default=None):
        self.skipkeys = skipkeys
        self.ensure_ascii = ensure_ascii
        self.check_circular = check_circular
        self.allow_nan = allow_nan
        self.sort_keys = sort_keys
        self.indent = indent
        if separators is not None:
            self.item_separator, self.key_separator = separators
        elif indent is not None:
            self.item_separator = ','
        if default is not None:
            self.default = default

    def default(self, o):
        raise TypeError(f'Object of type {o.__class__.__name__} '
                        f'is not JSON serializable')

    def encode(self, o):
        return ''.join(self.iterencode(o))

    def iterencode(self, o, _one_shot=False):
        # (The ids of the containers being encoded: a cycle is one seen
        # again before it is done.)
        markers = {} if self.check_circular else None
        return self._iter(o, markers, 0)

    def _scalar(self, o):
        return _zy_dumps(o, ensure_ascii=self.ensure_ascii,
                         allow_nan=self.allow_nan)

    def _newline(self, level):
        if self.indent is None:
            return None
        ind = ' ' * self.indent if isinstance(self.indent, int) else self.indent
        return '\n' + ind * level

    def _iter(self, o, markers, level):
        if isinstance(o, str) or o is None or o is True or o is False or isinstance(o, (int, float)):
            yield self._scalar(o)
        elif isinstance(o, (list, tuple)):
            yield from self._iter_list(o, markers, level)
        elif isinstance(o, dict):
            yield from self._iter_dict(o, markers, level)
        else:
            mid = id(o)
            if markers is not None:
                if mid in markers:
                    raise ValueError("Circular reference detected")
                markers[mid] = True
            yield from self._iter(self.default(o), markers, level)
            if markers is not None:
                del markers[mid]

    def _iter_list(self, lst, markers, level):
        if not lst:
            yield '[]'
            return
        mid = id(lst)
        if markers is not None:
            if mid in markers:
                raise ValueError("Circular reference detected")
            markers[mid] = True
        yield '['
        nl = self._newline(level + 1)
        sep = self.item_separator
        if nl is not None:
            sep = sep + nl
            yield nl
        first = True
        for v in lst:
            if not first:
                yield sep
            first = False
            yield from self._iter(v, markers, level + 1)
        if nl is not None:
            yield self._newline(level)
        yield ']'
        if markers is not None:
            del markers[mid]

    def _iter_dict(self, dct, markers, level):
        if not dct:
            yield '{}'
            return
        mid = id(dct)
        if markers is not None:
            if mid in markers:
                raise ValueError("Circular reference detected")
            markers[mid] = True
        yield '{'
        nl = self._newline(level + 1)
        sep = self.item_separator
        if nl is not None:
            sep = sep + nl
            yield nl
        items = sorted(dct.items()) if self.sort_keys else dct.items()
        first = True
        for k, v in items:
            if isinstance(k, str):
                key = k
            elif isinstance(k, float):
                key = self._scalar(k)
            elif k is True:
                key = 'true'
            elif k is False:
                key = 'false'
            elif k is None:
                key = 'null'
            elif isinstance(k, int):
                key = str(int(k))
            elif self.skipkeys:
                continue
            else:
                raise TypeError(f'keys must be str, int, float, bool or None, '
                                f'not {k.__class__.__name__}')
            if not first:
                yield sep
            first = False
            yield self._scalar(key)
            yield self.key_separator
            yield from self._iter(v, markers, level + 1)
        if nl is not None:
            yield self._newline(level)
        yield '}'
        if markers is not None:
            del markers[mid]


def loads(s, *, cls=None, object_hook=None, parse_float=None, parse_int=None,
          parse_constant=None, object_pairs_hook=None, **kw):
    """The value of the JSON document `s` (str, bytes or bytearray). With a
    hook or a decoder class, the decoder below (CPython's, in Python);
    without, the native one."""
    if (cls is None and object_hook is None and parse_float is None and parse_int is None
            and parse_constant is None and object_pairs_hook is None and not kw):
        return _zy_loads(s)
    if isinstance(s, (bytes, bytearray)):
        s = s.decode("utf-8")
    elif not isinstance(s, str):
        raise TypeError("the JSON object must be str, bytes or bytearray, not " + type(s).__name__)
    if cls is not None:
        return cls(object_hook=object_hook, parse_float=parse_float, parse_int=parse_int,
                   parse_constant=parse_constant, object_pairs_hook=object_pairs_hook, **kw).decode(s)
    return JSONDecoder(object_hook=object_hook, parse_float=parse_float, parse_int=parse_int,
                       parse_constant=parse_constant, object_pairs_hook=object_pairs_hook,
                       **kw).decode(s)


def load(fp, *, cls=None, object_hook=None, parse_float=None, parse_int=None,
         parse_constant=None, object_pairs_hook=None, **kw):
    """`loads` of what `fp.read()` gives."""
    return loads(fp.read(), cls=cls, object_hook=object_hook, parse_float=parse_float,
                 parse_int=parse_int, parse_constant=parse_constant,
                 object_pairs_hook=object_pairs_hook, **kw)


# CPython's pure-Python decoder (Lib/json/decoder.py and scanner.py), for
# the hooks.

_NUMBER_RE = None
_WS = None
_WS_CHARS = ' \t\n\r'
_STRINGCHUNK = None
_BACKSLASH = {'"': '"', '\\': '\\', '/': '/', 'b': '\b', 'f': '\f', 'n': '\n', 'r': '\r', 't': '\t'}
_CONSTANTS = {'-Infinity': float('-inf'), 'Infinity': float('inf'), 'NaN': float('nan')}


def _init_re():
    global _NUMBER_RE, _WS, _STRINGCHUNK
    if _NUMBER_RE is None:
        flags = _re.VERBOSE | _re.MULTILINE | _re.DOTALL
        _NUMBER_RE = _re.compile(r'(-?(?:0|[1-9][0-9]*))(\.[0-9]+)?([eE][-+]?[0-9]+)?', flags)
        _WS = _re.compile(r'[ \t\n\r]*', flags)
        _STRINGCHUNK = _re.compile(r'(.*?)(["\\\x00-\x1f])', flags)


def _err(msg, doc, pos):
    lineno = doc.count('\n', 0, pos) + 1
    colno = pos - doc.rfind('\n', 0, pos)
    return JSONDecodeError('%s: line %d column %d (char %d)' % (msg, lineno, colno, pos))


def _decode_uXXXX(s, pos):
    esc = s[pos + 1:pos + 5]
    if len(esc) == 4 and esc[1] not in 'xX':
        try:
            return int(esc, 16)
        except ValueError:
            pass
    raise _err("Invalid \\uXXXX escape", s, pos)


def _scanstring(s, end, strict=True):
    _init_re()
    chunks = []
    begin = end - 1
    while True:
        chunk = _STRINGCHUNK.match(s, end)
        if chunk is None:
            raise _err("Unterminated string starting at", s, begin)
        end = chunk.end()
        content, terminator = chunk.groups()
        if content:
            chunks.append(content)
        if terminator == '"':
            break
        elif terminator != '\\':
            if strict:
                raise _err("Invalid control character %r at" % (terminator,), s, end - 1)
            chunks.append(terminator)
            continue
        try:
            esc = s[end]
        except IndexError:
            raise _err("Unterminated string starting at", s, begin)
        if esc != 'u':
            try:
                char = _BACKSLASH[esc]
            except KeyError:
                raise _err("Invalid \\escape: {0!r}".format(esc), s, end)
            end += 1
        else:
            uni = _decode_uXXXX(s, end)
            end += 5
            if 0xd800 <= uni <= 0xdbff and s[end:end + 2] == '\\u':
                uni2 = _decode_uXXXX(s, end + 1)
                if 0xdc00 <= uni2 <= 0xdfff:
                    uni = 0x10000 + (((uni - 0xd800) << 10) | (uni2 - 0xdc00))
                    end += 6
            char = chr(uni)
        chunks.append(char)
    return ''.join(chunks), end


class JSONDecoder:
    """CPython's `json.JSONDecoder` (in Python)."""

    def __init__(self, *, object_hook=None, parse_float=None, parse_int=None,
                 parse_constant=None, strict=True, object_pairs_hook=None):
        _init_re()
        self.object_hook = object_hook
        self.parse_float = parse_float or float
        self.parse_int = parse_int or int
        self.parse_constant = parse_constant or _CONSTANTS.__getitem__
        self.strict = strict
        self.object_pairs_hook = object_pairs_hook
        self.memo = {}

    def decode(self, s):
        obj, end = self.raw_decode(s, _WS.match(s, 0).end())
        end = _WS.match(s, end).end()
        if end != len(s):
            raise _err("Extra data", s, end)
        return obj

    def raw_decode(self, s, idx=0):
        try:
            obj, end = self._scan_once(s, idx)
        except StopIteration as err:
            raise _err("Expecting value", s, err.value)
        self.memo.clear()
        return obj, end

    def _scan_once(self, string, idx):
        try:
            nextchar = string[idx]
        except IndexError:
            raise StopIteration(idx) from None
        if nextchar == '"':
            return _scanstring(string, idx + 1, self.strict)
        elif nextchar == '{':
            return self._object(string, idx + 1)
        elif nextchar == '[':
            return self._array(string, idx + 1)
        elif nextchar == 'n' and string[idx:idx + 4] == 'null':
            return None, idx + 4
        elif nextchar == 't' and string[idx:idx + 4] == 'true':
            return True, idx + 4
        elif nextchar == 'f' and string[idx:idx + 5] == 'false':
            return False, idx + 5
        m = _NUMBER_RE.match(string, idx)
        if m is not None:
            integer, frac, exp = m.groups()
            if frac or exp:
                res = self.parse_float(integer + (frac or '') + (exp or ''))
            else:
                res = self.parse_int(integer)
            return res, m.end()
        elif nextchar == 'N' and string[idx:idx + 3] == 'NaN':
            return self.parse_constant('NaN'), idx + 3
        elif nextchar == 'I' and string[idx:idx + 8] == 'Infinity':
            return self.parse_constant('Infinity'), idx + 8
        elif nextchar == '-' and string[idx:idx + 9] == '-Infinity':
            return self.parse_constant('-Infinity'), idx + 9
        raise StopIteration(idx)

    def _object(self, s, end):
        pairs = []
        nextchar = s[end:end + 1]
        if nextchar != '"':
            if nextchar in _WS_CHARS:
                end = _WS.match(s, end).end()
                nextchar = s[end:end + 1]
            if nextchar == '}':
                if self.object_pairs_hook is not None:
                    return self.object_pairs_hook(pairs), end + 1
                pairs = {}
                if self.object_hook is not None:
                    pairs = self.object_hook(pairs)
                return pairs, end + 1
            elif nextchar != '"':
                raise _err("Expecting property name enclosed in double quotes", s, end)
        end += 1
        while True:
            key, end = _scanstring(s, end, self.strict)
            key = self.memo.setdefault(key, key)
            if s[end:end + 1] != ':':
                end = _WS.match(s, end).end()
                if s[end:end + 1] != ':':
                    raise _err("Expecting ':' delimiter", s, end)
            end += 1
            try:
                if s[end] in _WS_CHARS:
                    end += 1
                    if s[end] in _WS_CHARS:
                        end = _WS.match(s, end + 1).end()
            except IndexError:
                pass
            try:
                value, end = self._scan_once(s, end)
            except StopIteration as err:
                raise _err("Expecting value", s, err.value)
            pairs.append((key, value))
            try:
                nextchar = s[end]
                if nextchar in _WS_CHARS:
                    end = _WS.match(s, end + 1).end()
                    nextchar = s[end]
            except IndexError:
                nextchar = ''
            end += 1
            if nextchar == '}':
                break
            elif nextchar != ',':
                raise _err("Expecting ',' delimiter", s, end - 1)
            comma_idx = end - 1
            end = _WS.match(s, end).end()
            nextchar = s[end:end + 1]
            end += 1
            if nextchar != '"':
                if nextchar == '}':
                    raise _err("Illegal trailing comma before end of object", s, comma_idx)
                raise _err("Expecting property name enclosed in double quotes", s, end - 1)
        if self.object_pairs_hook is not None:
            return self.object_pairs_hook(pairs), end
        d = dict(pairs)
        if self.object_hook is not None:
            return self.object_hook(d), end
        return d, end

    def _array(self, s, end):
        values = []
        nextchar = s[end:end + 1]
        if nextchar in _WS_CHARS:
            end = _WS.match(s, end + 1).end()
            nextchar = s[end:end + 1]
        if nextchar == ']':
            return values, end + 1
        while True:
            try:
                value, end = self._scan_once(s, end)
            except StopIteration as err:
                raise _err("Expecting value", s, err.value)
            values.append(value)
            nextchar = s[end:end + 1]
            if nextchar in _WS_CHARS:
                end = _WS.match(s, end + 1).end()
                nextchar = s[end:end + 1]
            end += 1
            if nextchar == ']':
                break
            elif nextchar != ',':
                raise _err("Expecting ',' delimiter", s, end - 1)
            comma_idx = end - 1
            try:
                if s[end] in _WS_CHARS:
                    end += 1
                    if s[end] in _WS_CHARS:
                        end = _WS.match(s, end + 1).end()
                nextchar = s[end:end + 1]
            except IndexError:
                pass
            if nextchar == ']':
                raise _err("Illegal trailing comma before end of array", s, comma_idx)
        return values, end
