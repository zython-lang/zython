"""A JSON parser and serializer written by hand, checked against the json
module: string escapes and surrogate pairs, numbers with exponents, nested
containers, error messages with line and column, pretty printing with
sorted keys, and a JSON Pointer / path query helper.
"""
import json
import math


class ParseError(ValueError):
    def __init__(self, msg, text, pos):
        line = text.count("\n", 0, pos) + 1
        col = pos - (text.rfind("\n", 0, pos) + 1) + 1
        super().__init__(f"{msg} at line {line} column {col}")
        self.pos = pos


class Parser:
    def __init__(self, text):
        self.s = text
        self.i = 0

    def error(self, msg):
        raise ParseError(msg, self.s, self.i)

    def ws(self):
        while self.i < len(self.s) and self.s[self.i] in " \t\r\n":
            self.i += 1

    def parse(self):
        self.ws()
        v = self.value()
        self.ws()
        if self.i != len(self.s):
            self.error("extra data")
        return v

    def value(self):
        if self.i >= len(self.s):
            self.error("unexpected end")
        c = self.s[self.i]
        if c == "{":
            return self.obj()
        if c == "[":
            return self.arr()
        if c == '"':
            return self.string()
        if c in "-0123456789":
            return self.number()
        for word, val in (("true", True), ("false", False), ("null", None)):
            if self.s.startswith(word, self.i):
                self.i += len(word)
                return val
        self.error(f"unexpected character {c!r}")

    def obj(self):
        self.i += 1
        out = {}
        self.ws()
        if self.s[self.i:self.i + 1] == "}":
            self.i += 1
            return out
        while True:
            self.ws()
            if self.s[self.i:self.i + 1] != '"':
                self.error("expected a string key")
            k = self.string()
            self.ws()
            if self.s[self.i:self.i + 1] != ":":
                self.error("expected ':'")
            self.i += 1
            self.ws()
            out[k] = self.value()
            self.ws()
            c = self.s[self.i:self.i + 1]
            self.i += 1
            if c == "}":
                return out
            if c != ",":
                self.i -= 1
                self.error("expected ',' or '}'")

    def arr(self):
        self.i += 1
        out = []
        self.ws()
        if self.s[self.i:self.i + 1] == "]":
            self.i += 1
            return out
        while True:
            self.ws()
            out.append(self.value())
            self.ws()
            c = self.s[self.i:self.i + 1]
            self.i += 1
            if c == "]":
                return out
            if c != ",":
                self.i -= 1
                self.error("expected ',' or ']'")

    ESC = {'"': '"', "\\": "\\", "/": "/", "b": "\b", "f": "\f", "n": "\n", "r": "\r", "t": "\t"}

    def string(self):
        self.i += 1
        out = []
        while True:
            if self.i >= len(self.s):
                self.error("unterminated string")
            c = self.s[self.i]
            if c == '"':
                self.i += 1
                return "".join(out)
            if c == "\\":
                e = self.s[self.i + 1:self.i + 2]
                if e == "u":
                    code = self.hex4(self.i + 2)
                    self.i += 6
                    if 0xD800 <= code < 0xDC00 and self.s[self.i:self.i + 2] == "\\u":
                        low = self.hex4(self.i + 2)
                        if 0xDC00 <= low < 0xE000:
                            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                            self.i += 6
                    out.append(chr(code))
                    continue
                if e not in self.ESC:
                    self.error(f"invalid escape {e!r}")
                out.append(self.ESC[e])
                self.i += 2
                continue
            if ord(c) < 0x20:
                self.error("control character in string")
            out.append(c)
            self.i += 1

    def hex4(self, at):
        h = self.s[at:at + 4]
        if len(h) != 4 or any(ch not in "0123456789abcdefABCDEF" for ch in h):
            self.error("bad \\u escape")
        return int(h, 16)

    def number(self):
        start = self.i
        s = self.s
        if s[self.i] == "-":
            self.i += 1
        if s[self.i:self.i + 1] == "0":
            self.i += 1
        elif s[self.i:self.i + 1].isdigit():
            while self.i < len(s) and s[self.i].isdigit():
                self.i += 1
        else:
            self.error("bad number")
        is_float = False
        if s[self.i:self.i + 1] == ".":
            is_float = True
            self.i += 1
            if not s[self.i:self.i + 1].isdigit():
                self.error("digits expected after '.'")
            while self.i < len(s) and s[self.i].isdigit():
                self.i += 1
        if s[self.i:self.i + 1] in ("e", "E"):
            is_float = True
            self.i += 1
            if s[self.i:self.i + 1] in ("+", "-"):
                self.i += 1
            if not s[self.i:self.i + 1].isdigit():
                self.error("digits expected in exponent")
            while self.i < len(s) and s[self.i].isdigit():
                self.i += 1
        text = s[start:self.i]
        return float(text) if is_float else int(text)


def dumps(v, indent=None, level=0):
    pad = "" if indent is None else "\n" + " " * (indent * (level + 1))
    end = "" if indent is None else "\n" + " " * (indent * level)
    sep = ", " if indent is None else ","
    if v is None:
        return "null"
    if v is True:
        return "true"
    if v is False:
        return "false"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, float):
        if math.isnan(v) or math.isinf(v):
            raise ValueError("out of range float")
        return repr(v)
    if isinstance(v, str):
        out = ['"']
        for ch in v:
            if ch in '"\\':
                out.append("\\" + ch)
            elif ch == "\n":
                out.append("\\n")
            elif ch == "\t":
                out.append("\\t")
            elif ord(ch) < 0x20:
                out.append(f"\\u{ord(ch):04x}")
            elif ord(ch) > 0x7E:
                code = ord(ch)
                if code > 0xFFFF:
                    code -= 0x10000
                    out.append(f"\\u{0xD800 + (code >> 10):04x}\\u{0xDC00 + (code & 0x3FF):04x}")
                else:
                    out.append(f"\\u{code:04x}")
            else:
                out.append(ch)
        out.append('"')
        return "".join(out)
    if isinstance(v, (list, tuple)):
        if not v:
            return "[]"
        return "[" + sep.join(pad + dumps(x, indent, level + 1) for x in v) + end + "]"
    if isinstance(v, dict):
        if not v:
            return "{}"
        items = sorted(v.items())
        return "{" + sep.join(pad + dumps(str(k)) + ": " + dumps(x, indent, level + 1) for k, x in items) + end + "}"
    raise TypeError(f"Object of type {type(v).__name__} is not JSON serializable")


def pointer(doc, path):
    if path == "":
        return doc
    for raw in path.lstrip("/").split("/"):
        part = raw.replace("~1", "/").replace("~0", "~")
        if isinstance(doc, list):
            doc = doc[int(part)]
        else:
            doc = doc[part]
    return doc


DOC = r"""
{
  "name": "Zython \"core\"",
  "version": [0, 1, 0],
  "ratio": -12.5e-3,
  "big": 12345678901234567890,
  "flags": {"fast": true, "safe": false, "extra": null},
  "unicode": "café 🚀 中",
  "escapes": "tab\there\nnewline \/ slash \\ backslash",
  "nested": [[1, [2, [3, [4]]]], {"a/b": 1, "m~n": 2}],
  "empty": [{}, []]
}
"""

BAD = ['{"a": 1,}', '[1, 2', '{"a" 1}', '"\\x"', '01', '[1.]', '{"k": tru}', '"line\nbreak"', '[1] 2', '-']


def main():
    mine = Parser(DOC).parse()
    ref = json.loads(DOC)
    print("same as json module:", mine == ref)
    print("keys:", sorted(mine), "big:", mine["big"], type(mine["big"]).__name__, "ratio:", mine["ratio"])
    print("unicode:", mine["unicode"], [hex(ord(c)) for c in mine["unicode"][-3:]])
    out = dumps(mine)
    print("round trip:", Parser(out).parse() == mine, "json agrees:", json.loads(out) == mine)
    print("matches json.dumps:", out == json.dumps(mine, sort_keys=True))
    print(dumps({"z": [1, {"y": None}], "a": "x"}, indent=2))
    for path in ["/name", "/version/1", "/nested/0/1/1/0", "/nested/1/a~1b", "/nested/1/m~0n", ""]:
        v = pointer(mine, path)
        print(f"{path or '(root)':<18} -> {json.dumps(v)[:40]}")
    for text in BAD:
        try:
            r = Parser(text).parse()
            print(f"{text!r:<20} parsed: {r!r}")
        except ParseError as e:
            print(f"{text!r:<20} {e}")
        try:
            json.loads(text)
            agrees = "json accepts"
        except json.JSONDecodeError:
            agrees = "json rejects too"
        print(" " * 21, agrees)
    for bad in (float("nan"), {1, 2}):
        try:
            dumps(bad)
        except (ValueError, TypeError) as e:
            print("dumps error:", e)


if __name__ == "__main__":
    main()
