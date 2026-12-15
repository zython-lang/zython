"""_string: the string parsing that `string.Formatter` builds on.

In CPython these two functions are C (Objects/stringlib/unicode_format.h).
`formatter_parser(s)` splits a format string into
`(literal, field_name, format_spec, conversion)` tuples and
`formatter_field_name_split(name)` splits a field name into its first part
and an iterator over its `.attribute` and `[index]` parts. The results and
the `ValueError` messages are CPython's.
"""

__zy_c_module__ = True

def _get_integer(s):
    # The index a run of decimal digits spells, or -1 (not all digits, or
    # empty), or -2 (more digits than a Py_ssize_t holds: an error).
    if len(s) == 0:
        return -1
    limit = (1 << 63) - 1
    acc = 0
    for ch in s:
        if not ch.isdecimal():
            return -1
        digit = int(ch)
        if acc > (limit - digit) // 10:
            return -2
        acc = acc * 10 + digit
    return acc


def formatter_parser(s):
    if not isinstance(s, str):
        raise TypeError("expected str, got " + type(s).__name__)
    return _parse(s)


def _parse(s):
    n = len(s)
    pos = 0
    while pos < n:
        start = pos
        c = ""
        markup_follows = False
        while pos < n:
            c = s[pos]
            pos += 1
            if c == "{" or c == "}":
                markup_follows = True
                break
        at_end = pos >= n
        length = pos - start
        if c == "}" and (at_end or s[pos] != "}"):
            raise ValueError("Single '}' encountered in format string")
        if at_end and c == "{":
            raise ValueError("Single '{' encountered in format string")
        if not at_end:
            if c == s[pos]:
                # An escaped brace: the text so far, with one of them.
                pos += 1
                markup_follows = False
            else:
                length -= 1
        literal = s[start:start + length]
        if not markup_follows:
            yield (literal, None, None, None)
            continue
        # A field: its name runs to ':', '!' or '}', and `[...]` may hold
        # any of them.
        name_start = pos
        c = ""
        while pos < n:
            c = s[pos]
            pos += 1
            if c == "{":
                raise ValueError("unexpected '{' in field name")
            if c == "[":
                while pos < n and s[pos] != "]":
                    pos += 1
                continue
            if c == "}" or c == ":" or c == "!":
                break
        field_name = s[name_start:pos - 1]
        spec = ""
        conversion = None
        if c == "!" or c == ":":
            done = False
            if c == "!":
                if pos >= n:
                    raise ValueError("end of string while looking for conversion specifier")
                conversion = s[pos]
                pos += 1
                if pos < n:
                    c = s[pos]
                    pos += 1
                    if c == "}":
                        done = True
                    elif c != ":":
                        raise ValueError("expected ':' after conversion specifier")
            if not done:
                spec_start = pos
                count = 1
                closed = False
                while pos < n:
                    c = s[pos]
                    pos += 1
                    if c == "{":
                        count += 1
                    elif c == "}":
                        count -= 1
                        if count == 0:
                            spec = s[spec_start:pos - 1]
                            closed = True
                            break
                if not closed:
                    raise ValueError("unmatched '{' in format spec")
        elif c != "}":
            raise ValueError("expected '}' before end of string")
        yield (literal, field_name, spec, conversion)


def formatter_field_name_split(name):
    if not isinstance(name, str):
        raise TypeError("expected str, got " + type(name).__name__)
    n = len(name)
    i = 0
    while i < n and name[i] != "." and name[i] != "[":
        i += 1
    first = name[:i]
    idx = _get_integer(first)
    if idx == -2:
        raise ValueError("Too many decimal digits in format string")
    if idx != -1:
        return (idx, _rest(name, i))
    return (first, _rest(name, i))


def _rest(name, pos):
    # `(is_attribute, name_or_index)` for each `.attribute` and `[index]`.
    n = len(name)
    while pos < n:
        c = name[pos]
        pos += 1
        if c == ".":
            start = pos
            while pos < n and name[pos] != "." and name[pos] != "[":
                pos += 1
            part = name[start:pos]
            if len(part) == 0:
                raise ValueError("Empty attribute in format string")
            yield (True, part)
        elif c == "[":
            start = pos
            while pos < n and name[pos] != "]":
                pos += 1
            if pos >= n:
                raise ValueError("Missing ']' in format string")
            part = name[start:pos]
            pos += 1
            idx = _get_integer(part)
            if idx == -2:
                raise ValueError("Too many decimal digits in format string")
            if len(part) == 0:
                raise ValueError("Empty attribute in format string")
            yield (False, idx if idx != -1 else part)
        else:
            raise ValueError("Only '.' or '[' may follow ']' in format field specifier")
