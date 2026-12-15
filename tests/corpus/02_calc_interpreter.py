"""A small expression language: tokenizer, recursive-descent parser to an AST,
a tree-walking evaluator with scopes, closures and errors, and a pretty
printer. The script runs a fixed set of programs and prints their results.
"""
from dataclasses import dataclass
from typing import Any


class LangError(Exception):
    def __init__(self, msg, pos=None):
        super().__init__(msg if pos is None else f"{msg} at {pos}")
        self.pos = pos


# ── Tokens ───────────────────────────────────────────────────────────

KEYWORDS = {"let", "fn", "if", "then", "else", "while", "do", "end", "and", "or", "not", "true", "false", "print"}
SYMBOLS = ["==", "!=", "<=", ">=", "->", "+", "-", "*", "/", "%", "(", ")", ",", "<", ">", "=", ";", "[", "]"]


@dataclass
class Token:
    kind: str
    text: str
    pos: int

    def __repr__(self):
        return f"{self.kind}:{self.text}"


def tokenize(src):
    tokens = []
    i = 0
    while i < len(src):
        c = src[i]
        if c.isspace():
            i += 1
            continue
        if c == "#":
            while i < len(src) and src[i] != "\n":
                i += 1
            continue
        if c.isdigit():
            j = i
            while j < len(src) and (src[j].isdigit() or src[j] == "."):
                j += 1
            text = src[i:j]
            if text.count(".") > 1:
                raise LangError(f"bad number {text!r}", i)
            tokens.append(Token("num", text, i))
            i = j
            continue
        if c.isalpha() or c == "_":
            j = i
            while j < len(src) and (src[j].isalnum() or src[j] == "_"):
                j += 1
            word = src[i:j]
            tokens.append(Token("kw" if word in KEYWORDS else "name", word, i))
            i = j
            continue
        if c == '"':
            j = i + 1
            buf = []
            while j < len(src) and src[j] != '"':
                if src[j] == "\\" and j + 1 < len(src):
                    buf.append({"n": "\n", "t": "\t"}.get(src[j + 1], src[j + 1]))
                    j += 2
                else:
                    buf.append(src[j])
                    j += 1
            if j >= len(src):
                raise LangError("unterminated string", i)
            tokens.append(Token("str", "".join(buf), i))
            i = j + 1
            continue
        for s in SYMBOLS:
            if src.startswith(s, i):
                tokens.append(Token("sym", s, i))
                i += len(s)
                break
        else:
            raise LangError(f"unexpected character {c!r}", i)
    tokens.append(Token("eof", "", len(src)))
    return tokens


# ── AST ──────────────────────────────────────────────────────────────

@dataclass
class Num:
    value: float


@dataclass
class Str:
    value: str


@dataclass
class Bool:
    value: bool


@dataclass
class Var:
    name: str
    pos: int


@dataclass
class ListLit:
    items: list


@dataclass
class Index:
    target: Any
    index: Any


@dataclass
class Unary:
    op: str
    operand: Any


@dataclass
class Binary:
    op: str
    left: Any
    right: Any
    pos: int


@dataclass
class Call:
    func: Any
    args: list
    pos: int


@dataclass
class Lambda:
    params: list
    body: Any


@dataclass
class Let:
    name: str
    value: Any


@dataclass
class Assign:
    name: str
    value: Any
    pos: int


@dataclass
class If:
    cond: Any
    then: Any
    other: Any


@dataclass
class While:
    cond: Any
    body: Any


@dataclass
class Block:
    exprs: list


@dataclass
class Print:
    args: list


# ── Parser ───────────────────────────────────────────────────────────

class Parser:
    PRECEDENCE = [("or",), ("and",), ("==", "!="), ("<", "<=", ">", ">="), ("+", "-"), ("*", "/", "%")]

    def __init__(self, tokens):
        self.tokens = tokens
        self.i = 0

    def peek(self):
        return self.tokens[self.i]

    def next(self):
        t = self.tokens[self.i]
        self.i += 1
        return t

    def at(self, text):
        t = self.peek()
        return t.text == text and t.kind in ("sym", "kw")

    def expect(self, text):
        t = self.next()
        if t.text != text:
            raise LangError(f"expected {text!r}, got {t.text or 'end of input'!r}", t.pos)
        return t

    def program(self):
        exprs = [self.statement()]
        while self.at(";"):
            self.next()
            if self.peek().kind == "eof":
                break
            exprs.append(self.statement())
        if self.peek().kind != "eof":
            t = self.peek()
            raise LangError(f"unexpected {t.text!r}", t.pos)
        return Block(exprs)

    def block_until(self, *ends):
        exprs = [self.statement()]
        while self.at(";"):
            self.next()
            if any(self.at(e) for e in ends):
                break
            exprs.append(self.statement())
        return Block(exprs) if len(exprs) > 1 else exprs[0]

    def statement(self):
        if self.at("let"):
            self.next()
            name = self.next()
            if name.kind != "name":
                raise LangError("expected a name after let", name.pos)
            self.expect("=")
            return Let(name.text, self.expr())
        if self.at("print"):
            self.next()
            args = [self.expr()]
            while self.at(","):
                self.next()
                args.append(self.expr())
            return Print(args)
        t = self.peek()
        if t.kind == "name" and self.tokens[self.i + 1].text == "=":
            self.i += 2
            return Assign(t.text, self.expr(), t.pos)
        return self.expr()

    def expr(self, level=0):
        if level == len(self.PRECEDENCE):
            return self.unary()
        left = self.expr(level + 1)
        while self.peek().text in self.PRECEDENCE[level] and self.peek().kind in ("sym", "kw"):
            op = self.next()
            right = self.expr(level + 1)
            left = Binary(op.text, left, right, op.pos)
        return left

    def unary(self):
        if self.at("-") or self.at("not"):
            op = self.next().text
            return Unary(op, self.unary())
        return self.postfix()

    def postfix(self):
        node = self.primary()
        while True:
            if self.at("("):
                t = self.next()
                args = []
                if not self.at(")"):
                    args.append(self.expr())
                    while self.at(","):
                        self.next()
                        args.append(self.expr())
                self.expect(")")
                node = Call(node, args, t.pos)
            elif self.at("["):
                self.next()
                idx = self.expr()
                self.expect("]")
                node = Index(node, idx)
            else:
                return node

    def primary(self):
        t = self.next()
        if t.kind == "num":
            return Num(float(t.text) if "." in t.text else int(t.text))
        if t.kind == "str":
            return Str(t.text)
        if t.kind == "name":
            return Var(t.text, t.pos)
        if t.text in ("true", "false"):
            return Bool(t.text == "true")
        if t.text == "(":
            e = self.expr()
            self.expect(")")
            return e
        if t.text == "[":
            items = []
            if not self.at("]"):
                items.append(self.expr())
                while self.at(","):
                    self.next()
                    items.append(self.expr())
            self.expect("]")
            return ListLit(items)
        if t.text == "fn":
            self.expect("(")
            params = []
            if not self.at(")"):
                params.append(self.next().text)
                while self.at(","):
                    self.next()
                    params.append(self.next().text)
            self.expect(")")
            self.expect("->")
            body = self.block_until("end")
            self.expect("end")
            return Lambda(params, body)
        if t.text == "if":
            cond = self.expr()
            self.expect("then")
            then = self.block_until("else", "end")
            other = None
            if self.at("else"):
                self.next()
                other = self.block_until("end")
            self.expect("end")
            return If(cond, then, other)
        if t.text == "while":
            cond = self.expr()
            self.expect("do")
            body = self.block_until("end")
            self.expect("end")
            return While(cond, body)
        raise LangError(f"unexpected {t.text or 'end of input'!r}", t.pos)


# ── Evaluator ────────────────────────────────────────────────────────

class Env:
    def __init__(self, parent=None):
        self.vars = {}
        self.parent = parent

    def find(self, name):
        env = self
        while env is not None:
            if name in env.vars:
                return env
            env = env.parent
        return None

    def get(self, name, pos):
        env = self.find(name)
        if env is None:
            raise LangError(f"undefined variable {name!r}", pos)
        return env.vars[name]


class Function:
    def __init__(self, params, body, env, name="<fn>"):
        self.params = params
        self.body = body
        self.env = env
        self.name = name

    def __repr__(self):
        return f"<fn {self.name}/{len(self.params)}>"


class Interpreter:
    def __init__(self, out):
        self.out = out
        self.steps = 0
        self.globals = Env()
        self.globals.vars["len"] = ("builtin", lambda xs: len(xs))
        self.globals.vars["str"] = ("builtin", lambda x: show(x))
        self.globals.vars["sqrt"] = ("builtin", lambda x: x ** 0.5)

    def tick(self):
        self.steps += 1
        if self.steps > 100000:
            raise LangError("step limit exceeded")

    def eval(self, node, env):
        self.tick()
        kind = type(node).__name__
        if kind == "Num" or kind == "Str" or kind == "Bool":
            return node.value
        if kind == "Var":
            return env.get(node.name, node.pos)
        if kind == "ListLit":
            return [self.eval(x, env) for x in node.items]
        if kind == "Index":
            target = self.eval(node.target, env)
            idx = self.eval(node.index, env)
            if not isinstance(target, list) or not isinstance(idx, int):
                raise LangError("only lists can be indexed by integers")
            if not -len(target) <= idx < len(target):
                raise LangError(f"index {idx} out of range for list of {len(target)}")
            return target[idx]
        if kind == "Unary":
            v = self.eval(node.operand, env)
            if node.op == "-":
                return -v
            return not truthy(v)
        if kind == "Binary":
            return self.binary(node, env)
        if kind == "Let":
            v = self.eval(node.value, env)
            if isinstance(v, Function) and v.name == "<fn>":
                v.name = node.name
            env.vars[node.name] = v
            return v
        if kind == "Assign":
            target = env.find(node.name)
            if target is None:
                raise LangError(f"assignment to undeclared {node.name!r}", node.pos)
            v = self.eval(node.value, env)
            target.vars[node.name] = v
            return v
        if kind == "If":
            if truthy(self.eval(node.cond, env)):
                return self.eval(node.then, Env(env))
            return self.eval(node.other, Env(env)) if node.other is not None else None
        if kind == "While":
            result = None
            while truthy(self.eval(node.cond, env)):
                result = self.eval(node.body, Env(env))
            return result
        if kind == "Block":
            result = None
            for e in node.exprs:
                result = self.eval(e, env)
            return result
        if kind == "Lambda":
            return Function(node.params, node.body, env)
        if kind == "Call":
            return self.call(node, env)
        if kind == "Print":
            self.out.append(" ".join(show(self.eval(a, env)) for a in node.args))
            return None
        raise LangError(f"cannot evaluate {kind}")

    def binary(self, node, env):
        if node.op == "and":
            left = self.eval(node.left, env)
            return self.eval(node.right, env) if truthy(left) else left
        if node.op == "or":
            left = self.eval(node.left, env)
            return left if truthy(left) else self.eval(node.right, env)
        a = self.eval(node.left, env)
        b = self.eval(node.right, env)
        op = node.op
        if op == "+":
            if isinstance(a, str) or isinstance(b, str):
                return show(a) + show(b)
            if isinstance(a, list) and isinstance(b, list):
                return a + b
        if op in ("+", "-", "*", "/", "%", "<", "<=", ">", ">="):
            if not (isinstance(a, (int, float)) and isinstance(b, (int, float))) or isinstance(a, bool) or isinstance(b, bool):
                raise LangError(f"cannot apply {op} to {typename(a)} and {typename(b)}", node.pos)
        if op == "+":
            return a + b
        if op == "-":
            return a - b
        if op == "*":
            return a * b
        if op in ("/", "%"):
            if b == 0:
                raise LangError("division by zero", node.pos)
            if op == "%":
                return a % b
            q = a / b
            return int(q) if isinstance(a, int) and isinstance(b, int) and a % b == 0 else q
        if op == "<":
            return a < b
        if op == "<=":
            return a <= b
        if op == ">":
            return a > b
        if op == ">=":
            return a >= b
        if op == "==":
            return a == b
        if op == "!=":
            return a != b
        raise LangError(f"unknown operator {op}", node.pos)

    def call(self, node, env):
        f = self.eval(node.func, env)
        args = [self.eval(a, env) for a in node.args]
        if isinstance(f, tuple) and f[0] == "builtin":
            return f[1](*args)
        if not isinstance(f, Function):
            raise LangError(f"{typename(f)} is not callable", node.pos)
        if len(args) != len(f.params):
            raise LangError(f"{f.name} takes {len(f.params)} argument(s), got {len(args)}", node.pos)
        local = Env(f.env)
        for p, a in zip(f.params, args):
            local.vars[p] = a
        return self.eval(f.body, local)


def truthy(v):
    return v not in (None, False, 0, "", [])


def typename(v):
    if isinstance(v, bool):
        return "bool"
    if isinstance(v, int):
        return "int"
    if isinstance(v, float):
        return "float"
    if isinstance(v, str):
        return "string"
    if isinstance(v, list):
        return "list"
    if v is None:
        return "nothing"
    return "function"


def show(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if v is None:
        return "nothing"
    if isinstance(v, float):
        return f"{v:.6g}"
    if isinstance(v, list):
        return "[" + ", ".join(show(x) for x in v) + "]"
    if isinstance(v, (int, str)):
        return str(v)
    return repr(v)


def pretty(node, depth=0):
    pad = "  " * depth
    kind = type(node).__name__
    if kind in ("Num", "Str", "Bool"):
        return pad + repr(node.value)
    if kind == "Var":
        return pad + node.name
    if kind == "Binary":
        return f"{pad}({node.op}\n{pretty(node.left, depth + 1)}\n{pretty(node.right, depth + 1)})"
    if kind == "Call":
        inner = "\n".join(pretty(a, depth + 1) for a in node.args)
        return f"{pad}(call {pretty(node.func).strip()}" + ("\n" + inner if inner else "") + ")"
    if kind == "Let":
        return f"{pad}(let {node.name}\n{pretty(node.value, depth + 1)})"
    if kind == "Block":
        return "\n".join(pretty(e, depth) for e in node.exprs)
    return f"{pad}<{kind}>"


PROGRAMS = [
    "1 + 2 * 3 - 4 / 2",
    "let x = 10; let y = x * x; y - x",
    'let greet = fn(name) -> "hello, " + name end; greet("world")',
    "let fact = fn(n) -> if n <= 1 then 1 else n * fact(n - 1) end end; fact(10)",
    "let fib = fn(n) -> if n < 2 then n else fib(n - 1) + fib(n - 2) end end; [fib(5), fib(10), fib(15)]",
    "let make = fn(k) -> fn(x) -> x * k end end; let triple = make(3); triple(7) + make(2)(5)",
    "let i = 0; let s = 0; while i < 100 do i = i + 1; s = s + i end; s",
    "let xs = [3, 1, 4, 1, 5, 9, 2, 6]; let best = 0; let i = 0; while i < len(xs) do if xs[i] > best then best = xs[i] end; i = i + 1 end; print \"max\", best",
    "sqrt(2) * sqrt(2)",
    "7 / 2 + 8 / 4",
    "not (1 < 2 and 3 > 4) or false",
    "1 / 0",
    "undefined_name + 1",
    "let f = fn(a, b) -> a end; f(1)",
    "[1, 2, 3][5]",
    '"abc" * 2',
    "let x = 1; x = x + ; 3",
    "let loop = fn(n) -> loop(n + 1) end; loop(0)",
    '"unterminated',
    "let q = 3 @ 4",
]


def main():
    for src in PROGRAMS:
        out = []
        interp = Interpreter(out)
        try:
            tree = Parser(tokenize(src)).program()
            value = interp.eval(tree, interp.globals)
            for line in out:
                print("  |", line)
            print(f"{src[:60]:<60} => {show(value)}  [{interp.steps} steps]")
        except LangError as e:
            print(f"{src[:60]:<60} !! {e}")
        except RecursionError:
            print(f"{src[:60]:<60} !! recursion too deep")
    print(pretty(Parser(tokenize("let z = f(1, 2 + 3) * 4")).program()))


if __name__ == "__main__":
    main()
