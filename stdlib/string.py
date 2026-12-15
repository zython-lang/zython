"""string: common character sets and small text helpers."""

whitespace = " \t\n\r\x0b\x0c"
ascii_lowercase = "abcdefghijklmnopqrstuvwxyz"
ascii_uppercase = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
ascii_letters = ascii_lowercase + ascii_uppercase
digits = "0123456789"
hexdigits = "0123456789abcdefABCDEF"
octdigits = "01234567"
punctuation = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
printable = digits + ascii_letters + punctuation + whitespace


def capwords(s, sep=None):
    """Split `s` into words, capitalize each one and join them back."""
    if sep is None:
        return " ".join([w.capitalize() for w in s.split()])
    return sep.join([w.capitalize() for w in s.split(sep)])


# ---- Template: `$name` substitution --------------------------------------

import re as _re


class Template:
    """A text with `$name` / `${name}` placeholders (`$$` is a `$`)."""

    delimiter = "$"
    idpattern = r"(?a:[_a-z][_a-z0-9]*)"
    braceidpattern = None
    flags = _re.IGNORECASE

    def __init__(self, template):
        self.template = template
        delim = _re.escape(self.delimiter)
        ident = self.idpattern
        bident = self.braceidpattern or self.idpattern
        src = (delim + "(?:(?P<escaped>" + delim + ")|(?P<named>" + ident +
               ")|{(?P<braced>" + bident + ")}|(?P<invalid>))")
        self.pattern = _re.compile(src, self.flags)

    def _invalid(self, mo):
        i = mo.start("invalid")
        lines = self.template[:i].splitlines(keepends=True)
        if not lines:
            colno = 1
            lineno = 1
        else:
            colno = i - len("".join(lines[:-1]))
            lineno = len(lines)
        raise ValueError("Invalid placeholder in string: line %d, col %d" %
                         (lineno, colno))

    def _replace(self, mapping, safe):
        out = []
        last = 0
        for mo in self.pattern.finditer(self.template):
            out.append(self.template[last:mo.start()])
            last = mo.end()
            named = mo.group("named") or mo.group("braced")
            if named is not None:
                if safe and named not in mapping:
                    out.append(mo.group())
                else:
                    out.append(str(mapping[named]))
            elif mo.group("escaped") is not None:
                out.append(self.delimiter)
            elif safe:
                out.append(mo.group())
            else:
                self._invalid(mo)
        out.append(self.template[last:])
        return "".join(out)

    def substitute(self, mapping=None, /, **kws):
        """The text with every placeholder replaced (KeyError if one is missing)."""
        return self._replace(_merged(mapping, kws), False)

    def safe_substitute(self, mapping=None, /, **kws):
        """The text with the placeholders that have a value replaced."""
        return self._replace(_merged(mapping, kws), True)

    def is_valid(self):
        """Whether the text has no ill-formed placeholder."""
        for mo in self.pattern.finditer(self.template):
            if mo.group("invalid") is not None:
                return False
        return True

    def get_identifiers(self):
        """The placeholder names, in order, each once."""
        ids = []
        for mo in self.pattern.finditer(self.template):
            named = mo.group("named") or mo.group("braced")
            if named is not None and named not in ids:
                ids.append(named)
        return ids


def _merged(mapping, kws):
    d: dict = {}
    if mapping is not None:
        for k in mapping:
            d[k] = mapping[k]
    for k in kws:
        d[k] = kws[k]
    return d


# ---- Formatter: `str.format` as a class you can extend --------------------


def _parse_format(s):
    """The pieces of a format string: (literal, field, spec, conversion)."""
    out = []
    lit = []
    i = 0
    n = len(s)
    while i < n:
        ch = s[i]
        if ch == "{":
            if i + 1 < n and s[i + 1] == "{":
                # `{{`: a `{` that ends this piece of text.
                lit.append("{")
                out.append(("".join(lit), None, None, None))
                lit = []
                i += 2
                continue
            depth = 1
            j = i + 1
            while j < n and depth > 0:
                if s[j] == "{":
                    depth += 1
                elif s[j] == "}":
                    depth -= 1
                j += 1
            if depth != 0:
                raise ValueError("expected '}' before end of string")
            body = s[i + 1:j - 1]
            conv = None
            spec = ""
            # The field name ends at the first `!` or `:` outside brackets.
            k = 0
            br = 0
            while k < len(body):
                c = body[k]
                if c == "[":
                    br += 1
                elif c == "]":
                    br -= 1
                elif br == 0 and (c == "!" or c == ":"):
                    break
                k += 1
            name = body[:k]
            rest = body[k:]
            if rest.startswith("!"):
                if len(rest) < 2:
                    raise ValueError("end of string while looking for conversion specifier")
                conv = rest[1]
                rest = rest[2:]
                if rest != "" and not rest.startswith(":"):
                    raise ValueError("expected ':' after conversion specifier")
            if rest.startswith(":"):
                spec = rest[1:]
            out.append(("".join(lit), name, spec, conv))
            lit = []
            i = j
        elif ch == "}":
            if i + 1 < n and s[i + 1] == "}":
                lit.append("}")
                out.append(("".join(lit), None, None, None))
                lit = []
                i += 2
                continue
            raise ValueError("Single '}' encountered in format string")
        else:
            lit.append(ch)
            i += 1
    if lit:
        out.append(("".join(lit), None, None, None))
    return out


def _split_field(name):
    """`"0.attr[key]"` -> (0, [(True, "attr"), (False, "key")])."""
    k = 0
    while k < len(name) and name[k] != "." and name[k] != "[":
        k += 1
    first = name[:k]
    head = int(first) if first.isdigit() else first
    rest = []
    while k < len(name):
        if name[k] == ".":
            j = k + 1
            while j < len(name) and name[j] != "." and name[j] != "[":
                j += 1
            rest.append((True, name[k + 1:j]))
            k = j
        else:
            j = name.index("]", k)
            key = name[k + 1:j]
            rest.append((False, int(key) if key.isdigit() else key))
            k = j + 1
    return head, rest


class Formatter:
    """`str.format` with every step a method a subclass can replace."""

    def format(self, format_string, /, *args, **kwargs):
        return self.vformat(format_string, args, kwargs)

    def vformat(self, format_string, args, kwargs):
        used_args = set()
        result = self._vformat(format_string, args, kwargs, used_args, 2, 0)
        self.check_unused_args(used_args, args, kwargs)
        return result[0]

    def _vformat(self, format_string, args, kwargs, used_args, depth, auto):
        if depth < 0:
            raise ValueError("Max string recursion exceeded")
        out = []
        for literal, field, spec, conv in self.parse(format_string):
            if literal:
                out.append(literal)
            if field is None:
                continue
            first = _split_field(field)[0]
            if first == "":
                if auto is False:
                    raise ValueError("cannot switch from manual field specification to automatic field numbering")
                field = str(auto) + field
                auto += 1
            elif isinstance(first, int):
                if auto:
                    raise ValueError("cannot switch from automatic field numbering to manual field specification")
                auto = False
            got = self.get_field(field, args, kwargs)
            used_args.add(got[1])
            obj = self.convert_field(got[0], conv)
            sub = self._vformat(spec, args, kwargs, used_args, depth - 1, auto)
            auto = sub[1]
            out.append(self.format_field(obj, sub[0]))
        return ("".join(out), auto)

    def parse(self, format_string):
        return _parse_format(format_string)

    def get_field(self, field_name, args, kwargs):
        first, rest = _split_field(field_name)
        obj = self.get_value(first, args, kwargs)
        for is_attr, i in rest:
            if is_attr:
                obj = getattr(obj, i)
            else:
                obj = obj[i]
        return (obj, first)

    def get_value(self, key, args, kwargs):
        if isinstance(key, int):
            return args[key]
        return kwargs[key]

    def check_unused_args(self, used_args, args, kwargs):
        pass

    def format_field(self, value, format_spec):
        return format(value, format_spec)

    def convert_field(self, value, conversion):
        if conversion is None:
            return value
        if conversion == "s":
            return str(value)
        if conversion == "r":
            return repr(value)
        if conversion == "a":
            return ascii(value)
        raise ValueError("Unknown conversion specifier " + str(conversion))
