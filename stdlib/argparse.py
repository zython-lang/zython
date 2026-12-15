"""argparse: command-line option and argument parsing.

`ArgumentParser` with positional and optional arguments, the `store`,
`store_const`, `store_true`, `store_false`, `append`, `append_const`,
`count`, `help` and `version` actions, `nargs` (a number, `?`, `*`, `+`),
`type`, `choices`, `default`, `required`, `dest`, `metavar`, mutually
exclusive groups, argument groups and sub-commands. Help, usage and error
messages follow CPython's format.
"""

import os
import sys

SUPPRESS = "==SUPPRESS=="
OPTIONAL = "?"
ZERO_OR_MORE = "*"
ONE_OR_MORE = "+"
REMAINDER = "..."


class ArgumentError(Exception):
    pass


class ArgumentTypeError(Exception):
    pass


class Namespace:
    """The parsed values, as attributes."""

    def __init__(self, **kwargs):
        for k in kwargs:
            setattr(self, k, kwargs[k])

    def __contains__(self, key):
        return hasattr(self, key)

    def __repr__(self):
        parts = []
        for k in vars(self):
            parts.append(k + "=" + repr(getattr(self, k)))
        return "Namespace(" + ", ".join(parts) + ")"

    def __eq__(self, other):
        return vars(self) == vars(other)


def _identity(text):
    return text


class _Action:
    def __init__(self, option_strings, dest, action, nargs, const, default,
                 typ, choices, required, help, metavar, version):
        self.option_strings = option_strings
        self.dest = dest
        self.action = action
        self.nargs = nargs
        self.const = const
        self.default = default
        self.type = typ
        self.choices = choices
        self.required = required
        self.help = help
        self.metavar = metavar
        self.version = version
        self.group = -1


def _nargs_text(nargs):
    return str(nargs)


class _Group:
    def __init__(self, parser, title, description, exclusive, required):
        self.parser = parser
        self.title = title
        self.description = description
        self.exclusive = exclusive
        self.required = required
        self.index = -1

    def add_argument(self, *names, **kwargs):
        a = self.parser.add_argument(*names, **kwargs)
        a.group = self.index
        return a

    def add_mutually_exclusive_group(self, required=False):
        return self.parser.add_mutually_exclusive_group(required)


class _SubParsers:
    def __init__(self, parser, dest, title, help, required, metavar):
        self.parser = parser
        self.dest = dest
        self.title = title
        self.help = help
        self.required = required
        self.metavar = metavar
        self.names = []
        self.parsers = []
        self.helps = []

    def add_parser(self, name, help=None, description=None, aliases=None):
        prog = self.parser.prog + " " + name
        p = ArgumentParser(prog=prog, description=description)
        self.names.append(name)
        self.parsers.append(p)
        self.helps.append("" if help is None else help)
        if aliases is not None:
            for al in aliases:
                self.names.append(al)
                self.parsers.append(p)
                self.helps.append(SUPPRESS)
        return p


def _argv_rest():
    return sys.argv[1:]


def _prog_name(path):
    i = max(path.rfind("/"), path.rfind("\\"))
    return path[i + 1:] if i >= 0 else path


def _can_color():
    # As CPython 3.14 decides it for the help on stdout.
    env = os.environ
    pc = env.get("PYTHON_COLORS", "")
    if pc == "0":
        return False
    if pc == "1":
        return True
    if env.get("NO_COLOR", "") != "":
        return False
    if env.get("FORCE_COLOR", "") != "":
        return True
    if env.get("TERM", "") == "dumb":
        return False
    return os.isatty(1)


def _esc(code, text):
    return "\x1b[" + code + "m" + str(text) + "\x1b[0m"


def _color_usage_opt(part):
    # `[-n NUM]`, `[-a |`, `(-x`, `-b]`, `--flag`: the brackets stay plain.
    head = ""
    while len(part) > 0 and (part[0] == "[" or part[0] == "("):
        head = head + part[0]
        part = part[1:]
    tail = ""
    if part.endswith(" |"):
        tail = " |"
        part = part[:-2]
    while len(part) > 0 and (part[-1] == "]" or part[-1] == ")"):
        tail = part[-1] + tail
        part = part[:-1]
    sp = part.find(" ")
    opt = part if sp < 0 else part[:sp]
    code = "36" if opt.startswith("--") else "32"
    if sp < 0:
        return head + _esc(code, opt) + tail
    return head + "\x1b[" + code + "m" + opt + " \x1b[33m" + part[sp + 1:] + "\x1b[0m" + tail


def _color_invocation(options, args_text):
    shown = []
    for o in options:
        shown.append(_esc("1;36" if o.startswith("--") else "1;32", o))
    out = ", ".join(shown)
    if args_text != "":
        out = out + " " + _esc("1;33", args_text)
    return out


class ArgumentParser:
    def __init__(self, prog=None, usage=None, description=None, epilog=None,
                 add_help=True, exit_on_error=True, suggest_on_error=False,
                 color=True):
        self.prog = _prog_name(sys.argv[0]) if prog is None else prog
        self._color = color
        self.usage = usage
        self.description = description
        self.epilog = epilog
        self.exit_on_error = exit_on_error
        self.actions = []
        self.groups = []
        self.subparsers = []
        self.defaults = {}
        if add_help:
            self.add_argument("-h", "--help", action="help",
                              help="show this help message and exit")

    # ── declaring ─────────────────────────────────────────
    def add_argument(self, *names, action="store", nargs=None, const=None,
                     default=None, type=None, choices=None, required=None,
                     help=None, metavar=None, dest=None, version=None):
        opts = []
        for n in names:
            opts.append(n)
        positional = len(opts) == 1 and not opts[0].startswith("-")
        if dest is None:
            if positional:
                dest = opts[0]
            else:
                dest = ""
                for o in opts:
                    if o.startswith("--"):
                        dest = o[2:]
                        break
                if dest == "":
                    dest = opts[0].lstrip("-")
                dest = dest.replace("-", "_")
        if action == "version" and help is None:
            help = "show program's version number and exit"
        if action == "store_true":
            default = False if default is None else default
            const = True
            nargs = 0
        elif action == "store_false":
            default = True if default is None else default
            const = False
            nargs = 0
        elif action == "store_const" or action == "append_const" or action == "count" or action == "help" or action == "version":
            nargs = 0
        if required is None:
            required = positional and nargs != "?" and nargs != "*"
        conv = _identity if type is None else type
        a = _Action([] if positional else opts, dest, action, nargs, const, default,
                    conv, choices, required, help, metavar, version)
        self.actions.append(a)
        return a

    def add_argument_group(self, title=None, description=None):
        g = _Group(self, title, description, False, False)
        g.index = len(self.groups)
        self.groups.append(g)
        return g

    def add_mutually_exclusive_group(self, required=False):
        g = _Group(self, None, None, True, required)
        g.index = len(self.groups)
        self.groups.append(g)
        return g

    def add_subparsers(self, dest=None, title=None, help=None, required=False,
                       metavar=None):
        sp = _SubParsers(self, dest, title, help, required, metavar)
        self.subparsers.append(sp)
        return sp

    def set_defaults(self, **kwargs):
        for k in kwargs:
            self.defaults[k] = kwargs[k]

    def get_default(self, dest):
        for a in self.actions:
            if a.dest == dest:
                return a.default
        return self.defaults.get(dest)

    # ── help ─────────────────────────────────────────────
    def _metavar(self, a):
        if a.metavar is not None:
            return a.metavar
        if a.choices is not None:
            return "{" + ",".join(str(c) for c in a.choices) + "}"
        if len(a.option_strings) == 0:
            return a.dest
        return a.dest.upper()

    def _args_text(self, a):
        mv = self._metavar(a)
        n = a.nargs
        if n is None:
            return mv
        if n == "?":
            return "[" + mv + "]"
        if n == "*":
            return "[" + mv + " ...]"
        if n == "+":
            return mv + " [" + mv + " ...]"
        if n == 0:
            return ""
        return " ".join([mv] * n)

    def _width(self):
        cols = 80
        try:
            import shutil
            cols = shutil.get_terminal_size().columns
        except Exception:
            cols = 80
        return max(cols - 2, 11)

    def _usage_parts(self):
        opt_parts = []
        done_groups = []
        for a in self.actions:
            if len(a.option_strings) == 0 or a.help == SUPPRESS:
                continue
            if a.group >= 0 and self.groups[a.group].exclusive:
                # `[-a | -b]`: the members of a mutually exclusive group.
                if a.group in done_groups:
                    continue
                done_groups.append(a.group)
                g = self.groups[a.group]
                items = []
                for b in self.actions:
                    if b.group != a.group or b.help == SUPPRESS or len(b.option_strings) == 0:
                        continue
                    t = b.option_strings[0]
                    bt = self._args_text(b)
                    if bt != "":
                        t = t + " " + bt
                    items.append(t)
                # One word per member, as CPython wraps them: `[-a |`, `-b]`.
                if len(items) == 1:
                    opt_parts.append("(" + items[0] + ")" if g.required else "[" + items[0] + "]")
                    continue
                for j in range(len(items)):
                    t = items[j]
                    if j == 0:
                        t = ("(" if g.required else "[") + t
                    if j < len(items) - 1:
                        t = t + " |"
                    else:
                        t = t + (")" if g.required else "]")
                    opt_parts.append(t)
                continue
            text = a.option_strings[0]
            at = self._args_text(a)
            if at != "":
                text = text + " " + at
            if not a.required:
                text = "[" + text + "]"
            opt_parts.append(text)
        pos_parts = []
        for a in self.actions:
            if len(a.option_strings) == 0 and a.help != SUPPRESS:
                pos_parts.append(self._args_text(a))
        for sp in self.subparsers:
            pos_parts.append(self._sub_metavar(sp) + " ...")
        return opt_parts, pos_parts

    def format_usage(self):
        color = self._color and _can_color()
        prefix = "usage: "
        shown_prefix = _esc("1;34", prefix) if color else prefix
        if self.usage is not None:
            return shown_prefix + self.usage.replace("%(prog)s", self.prog) + "\n"
        opt_parts0, pos_parts0 = self._usage_parts()
        opt_parts = [str(x) for x in opt_parts0]
        pos_parts = [str(x) for x in pos_parts0]
        if color:
            # The layout is the plain text's; the colors go on each part.
            shown: dict[str, str] = {}
            shown[self.prog] = _esc("1;35", self.prog)
            for p in opt_parts:
                shown[p] = _color_usage_opt(p)
            for p in pos_parts:
                shown[p] = _esc("32", p)
            return shown_prefix + self._layout_usage(prefix, opt_parts, pos_parts, shown) + "\n"
        plain: dict[str, str] = {}
        return prefix + self._layout_usage(prefix, opt_parts, pos_parts, plain) + "\n"

    def _layout_usage(self, prefix, opt_parts, pos_parts, shown: dict[str, str]):
        # `shown`: the text each part is written as (colored), by part; the
        # widths are the plain text's.
        usage = " ".join([self.prog] + opt_parts + pos_parts)
        text_width = self._width()
        if len(prefix) + len(usage) <= text_width:
            return " ".join([_shown(shown, p) for p in [self.prog] + opt_parts + pos_parts])
        # CPython's wrapping: options after the program name, positionals
        # on lines of their own, all aligned after `usage: prog `.
        lines = []
        if len(prefix) + len(self.prog) <= 0.75 * text_width:
            indent = " " * (len(prefix) + len(self.prog) + 1)
            if len(opt_parts) > 0:
                lines = _get_lines([self.prog] + opt_parts, indent, text_width, len(prefix), shown)
                lines.extend(_get_lines(pos_parts, indent, text_width, -1, shown))
            elif len(pos_parts) > 0:
                lines = _get_lines([self.prog] + pos_parts, indent, text_width, len(prefix), shown)
            else:
                lines = [_shown(shown, self.prog)]
        else:
            indent = " " * len(prefix)
            parts = opt_parts + pos_parts
            lines = _get_lines(parts, indent, text_width, -1, shown)
            if len(lines) > 1:
                lines = []
                lines.extend(_get_lines(opt_parts, indent, text_width, -1, shown))
                lines.extend(_get_lines(pos_parts, indent, text_width, -1, shown))
            lines = [_shown(shown, self.prog)] + lines
        return "\n".join(lines)

    def _sub_metavar(self, sp):
        if sp.metavar is not None:
            return sp.metavar
        shown = []
        for i in range(len(sp.names)):
            if sp.helps[i] != SUPPRESS:
                shown.append(sp.names[i])
        return "{" + ",".join(shown) + "}"

    def _invocation(self, a):
        if len(a.option_strings) == 0:
            return self._metavar(a)
        at = self._args_text(a)
        if at == "":
            return ", ".join(a.option_strings)
        return ", ".join(a.option_strings) + " " + at

    def _help_position(self):
        longest = 0
        for a in self.actions:
            if a.help == SUPPRESS:
                continue
            longest = max(longest, len(self._invocation(a)) + 2)
        for sp in self.subparsers:
            longest = max(longest, len(self._sub_metavar(sp)) + 2)
            for i in range(len(sp.names)):
                if sp.helps[i] != SUPPRESS:
                    longest = max(longest, len(sp.names[i]) + 4)
        return min(longest + 2, 24)

    def _help_line(self, invocation, help, indent, help_pos, shown=None):
        # `shown`: the invocation as written (colored); widths are the plain one's.
        width = self._width()
        action_width = help_pos - indent - 2
        inv = invocation if shown is None else shown
        if help is None or help == "":
            return " " * indent + inv + "\n"
        if len(invocation) <= action_width:
            head = " " * indent + inv + " " * (action_width - len(invocation)) + "  "
        else:
            head = " " * indent + inv + "\n" + " " * help_pos
        lines = _wrap(help, max(width - help_pos, 11))
        out = head + lines[0] + "\n"
        for ln in lines[1:]:
            out = out + " " * help_pos + ln + "\n"
        return out

    def _untitled(self, a):
        return a.group < 0 or self.groups[a.group].title is None

    def _expand(self, a):
        h = a.help
        if h is None:
            return None
        h = h.replace("%(prog)s", self.prog)
        h = h.replace("%(default)s", str(a.default))
        if a.choices is not None:
            h = h.replace("%(choices)s", ", ".join(str(c) for c in a.choices))
        return h

    def _heading(self, text, color):
        return _esc("1;34", text) if color else text

    def _shown_invocation(self, a, color):
        if not color:
            return None
        if len(a.option_strings) == 0:
            return _esc("1;32", self._metavar(a))
        return _color_invocation(a.option_strings, self._args_text(a))

    def format_help(self):
        color = self._color and _can_color()
        out = self.format_usage()
        hp = self._help_position()
        width = self._width()
        if self.description is not None:
            out = out + "\n" + "\n".join(_wrap(self.description, width)) + "\n"
        positionals = [a for a in self.actions if len(a.option_strings) == 0 and self._untitled(a) and a.help != SUPPRESS]
        if len(positionals) > 0 or len(self.subparsers) > 0:
            out = out + "\n" + self._heading("positional arguments:", color) + "\n"
            for a in positionals:
                out = out + self._help_line(self._metavar(a), self._expand(a), 2, hp, self._shown_invocation(a, color))
            for sp in self.subparsers:
                sm = self._sub_metavar(sp)
                out = out + self._help_line(sm, sp.help, 2, hp, _esc("1;32", sm) if color else None)
                for i in range(len(sp.names)):
                    if sp.helps[i] != SUPPRESS:
                        out = out + self._help_line(sp.names[i], sp.helps[i], 4, hp, _esc("1;32", sp.names[i]) if color else None)
        optionals = [a for a in self.actions if len(a.option_strings) > 0 and self._untitled(a) and a.help != SUPPRESS]
        if len(optionals) > 0:
            out = out + "\n" + self._heading("options:", color) + "\n"
            for a in optionals:
                out = out + self._help_line(self._invocation(a), self._expand(a), 2, hp, self._shown_invocation(a, color))
        for g in self.groups:
            if g.title is None:
                continue
            out = out + "\n" + self._heading(g.title + ":", color) + "\n"
            if g.description is not None:
                out = out + "  " + g.description + "\n\n"
            for a in self.actions:
                if a.group == g.index and a.help != SUPPRESS:
                    out = out + self._help_line(self._invocation(a), self._expand(a), 2, hp, self._shown_invocation(a, color))
        if self.epilog is not None:
            out = out + "\n" + "\n".join(_wrap(self.epilog, width)) + "\n"
        return out

    def print_usage(self, file=None):
        sys.stdout.write(self.format_usage())

    def print_help(self, file=None):
        sys.stdout.write(self.format_help())

    def exit(self, status=0, message=None):
        if message is not None:
            sys.stderr.write(message)
        sys.exit(status)

    def error(self, message):
        sys.stderr.write(self.format_usage())
        self.exit(2, self.prog + ": error: " + message + "\n")

    # ── parsing ──────────────────────────────────────────
    def _find_option(self, text):
        for a in self.actions:
            for o in a.option_strings:
                if o == text:
                    return a
        # A unique prefix of a long option.
        if text.startswith("--"):
            found = []
            for a in self.actions:
                for o in a.option_strings:
                    if o.startswith(text):
                        found.append(a)
            if len(found) == 1:
                return found[0]
            if len(found) > 1:
                names = []
                for a in found:
                    for o in a.option_strings:
                        if o.startswith(text):
                            names.append(o)
                self.error("ambiguous option: " + text + " could match " + ", ".join(names))
        return None

    def _convert(self, a, text):
        try:
            value = a.type(text)
        except ArgumentTypeError as e:
            self.error("argument " + self._name(a) + ": " + str(e))
        except (ValueError, TypeError):
            tn = a.type.__name__
            self.error("argument " + self._name(a) + ": invalid " + tn + " value: " + repr(text))
        if a.choices is not None and value not in a.choices:
            shown = ", ".join(repr(c) for c in a.choices)
            self.error("argument " + self._name(a) + ": invalid choice: " + repr(value) + " (choose from " + shown + ")")
        return value

    def _name(self, a):
        if len(a.option_strings) == 0:
            return a.dest if a.metavar is None else a.metavar
        return "/".join(a.option_strings)

    def _store(self, ns, a, values, seen):
        seen.append(a)
        if a.action == "store":
            if a.nargs is None or a.nargs == "?":
                if len(values) == 0:
                    setattr(ns, a.dest, a.const)
                else:
                    setattr(ns, a.dest, self._convert(a, values[0]))
            else:
                setattr(ns, a.dest, [self._convert(a, v) for v in values])
        elif a.action == "store_const" or a.action == "store_true" or a.action == "store_false":
            setattr(ns, a.dest, a.const)
        elif a.action == "append":
            cur = getattr(ns, a.dest)
            items = [] if cur is None else list(cur)
            if a.nargs is None:
                items.append(self._convert(a, values[0]))
            else:
                items.append([self._convert(a, v) for v in values])
            setattr(ns, a.dest, items)
        elif a.action == "append_const":
            cur = getattr(ns, a.dest)
            items = [] if cur is None else list(cur)
            items.append(a.const)
            setattr(ns, a.dest, items)
        elif a.action == "count":
            cur = getattr(ns, a.dest)
            setattr(ns, a.dest, 1 if cur is None else cur + 1)
        elif a.action == "help":
            self.print_help()
            sys.exit(0)
        elif a.action == "version":
            v = "" if a.version is None else a.version.replace("%(prog)s", self.prog)
            sys.stdout.write(v + "\n")
            sys.exit(0)

    def _take(self, a, args, i, explicit):
        """The values an option takes, starting at `args[i]`."""
        if explicit is not None:
            if a.nargs == 0:
                self.error("argument " + self._name(a) + ": ignored explicit argument " + repr(explicit))
            return [explicit], i
        n = a.nargs
        if n == 0:
            return [], i
        if n is None:
            if i >= len(args) or (args[i].startswith("-") and len(args[i]) > 1 and not _is_number(args[i])):
                self.error("argument " + self._name(a) + ": expected one argument")
            return [args[i]], i + 1
        out = []
        while i < len(args) and not (args[i].startswith("-") and len(args[i]) > 1 and not _is_number(args[i])):
            if n == "?" and len(out) == 1:
                break
            if not (n == "?" or n == "*" or n == "+") and len(out) == n:
                break
            out.append(args[i])
            i += 1
        if n == "+" and len(out) == 0:
            self.error("argument " + self._name(a) + ": expected at least one argument")
        if not (n == "?" or n == "*" or n == "+") and len(out) != n:
            self.error("argument " + self._name(a) + ": expected " + str(n) + " arguments")
        return out, i

    def parse_args(self, args=None, namespace=None):
        ns, extras = self.parse_known_args(args, namespace)
        if len(extras) > 0:
            self.error("unrecognized arguments: " + " ".join(extras))
        return ns

    def _consume_runs(self, ns, pos_actions, runs, seen, extras):
        """The positionals given what each run of positional strings holds,
        in order, as CPython matches them: an action takes from the run it
        is reached in (the ones after it in that run leave what they need);
        what no action takes is an extra."""
        pi = 0
        for run in runs:
            # (What each action reached takes; an action matched by nothing
            # at the end of the run waits for a later one, as CPython's.)
            takes = []
            j = 0
            q = pi
            while q < len(pos_actions):
                a = pos_actions[q]
                n = a.nargs
                rem = len(run) - j
                later = 0
                for b in pos_actions[q + 1:]:
                    if b.nargs is None or b.nargs == "+":
                        later += 1
                    elif not (b.nargs == "?" or b.nargs == "*"):
                        later += int(b.nargs)
                avail = rem - later
                if n is None:
                    if rem < 1:
                        break
                    take = 1
                elif n == "?":
                    take = 1 if avail > 0 else 0
                elif n == "*":
                    take = avail if avail > 0 else 0
                elif n == "+":
                    if rem < 1:
                        break
                    take = avail if avail >= 1 else rem
                else:
                    cnt = int(n)
                    if rem < cnt:
                        break
                    take = cnt
                takes.append(take)
                j += take
                q += 1
            while len(takes) > 0 and takes[-1] == 0:
                takes.pop()
            j = 0
            for take in takes:
                a = pos_actions[pi]
                if take == 0:
                    setattr(ns, a.dest, a.default if (a.default is not None or a.nargs == "?") else [])
                else:
                    self._store(ns, a, run[j:j + take], seen)
                j += take
                pi += 1
            for x in run[j:]:
                extras.append(x)
        # (Those no run reached: `?` and `*` their defaults.)
        while pi < len(pos_actions):
            a = pos_actions[pi]
            if a.nargs == "?":
                setattr(ns, a.dest, a.default)
            elif a.nargs == "*":
                setattr(ns, a.dest, a.default if a.default is not None else [])
            pi += 1

    def parse_known_args(self, args=None, namespace=None):
        if args is None:
            args = _argv_rest()
        ns = Namespace() if namespace is None else namespace
        for a in self.actions:
            if a.action == "help" or a.action == "version":
                continue
            if not hasattr(ns, a.dest):
                d = a.default
                if isinstance(d, str) and a.type is not _identity and len(a.option_strings) > 0:
                    d = self._convert(a, d)
                setattr(ns, a.dest, d)
        for dk in self.defaults:
            if not hasattr(ns, dk):
                setattr(ns, dk, self.defaults[dk])
        for sp in self.subparsers:
            if sp.dest is not None and not hasattr(ns, sp.dest):
                setattr(ns, sp.dest, None)
        seen: list[_Action] = []
        extras = []
        positional = []
        i = 0
        only_positional = False
        n_pos = len([a for a in self.actions if len(a.option_strings) == 0])
        sub_args = []
        # (The positional strings in runs, each between two optional ones:
        # CPython gives the positionals what each run holds.)
        runs = [[]]
        while i < len(args):
            arg = args[i]
            if only_positional or not arg.startswith("-") or arg == "-" or _is_number(arg):
                positional.append(arg)
                runs[-1].append(arg)
                i += 1
                # The sub-command: everything after it is its own.
                if len(self.subparsers) > 0 and len(positional) == n_pos + 1:
                    sub_args = args[i:]
                    break
                continue
            if arg == "--":
                only_positional = True
                i += 1
                continue
            if len(runs[-1]) > 0:
                runs.append([])
            explicit = None
            name = arg
            if arg.startswith("--") and "=" in arg:
                eq = arg.index("=")
                name = arg[:eq]
                explicit = arg[eq + 1:]
            a = self._find_option(name)
            if a is None and not arg.startswith("--") and len(arg) > 2:
                # `-xVALUE` or `-abc` (flags combined).
                a = self._find_option(arg[:2])
                if a is not None:
                    if a.nargs == 0:
                        rest = arg[2:]
                        self._store(ns, a, [], seen)
                        while len(rest) > 0:
                            b = self._find_option("-" + rest[0])
                            if b is None:
                                self.error("unrecognized arguments: " + arg)
                            if b.nargs == 0:
                                self._store(ns, b, [], seen)
                                rest = rest[1:]
                            else:
                                self._store(ns, b, [rest[1:]] if len(rest) > 1 else [], seen)
                                rest = ""
                        i += 1
                        continue
                    explicit = arg[2:]
            if a is None:
                extras.append(arg)
                i += 1
                continue
            values, i = self._take(a, args, i + 1, explicit)
            self._store(ns, a, values, seen)
        # Positionals, in order, each taking what its `nargs` allows.
        pos_actions = [a for a in self.actions if len(a.option_strings) == 0]
        k = 0
        if len(self.subparsers) == 0:
            self._consume_runs(ns, pos_actions, runs, seen, extras)
            k = len(positional)
            pos_actions = []
        for pi in range(len(pos_actions)):
            a = pos_actions[pi]
            remaining_min = 0
            for b in pos_actions[pi + 1:]:
                if b.nargs is None:
                    remaining_min += 1
                elif b.nargs == "+":
                    remaining_min += 1
                elif not (b.nargs == "?" or b.nargs == "*"):
                    remaining_min += int(b.nargs)
            avail = len(positional) - k - remaining_min
            if len(self.subparsers) > 0:
                avail = min(avail, len(positional) - k)
            n = a.nargs
            if n is None:
                if k < len(positional):
                    self._store(ns, a, [positional[k]], seen)
                    k += 1
            elif n == "?":
                if avail > 0:
                    self._store(ns, a, [positional[k]], seen)
                    k += 1
                else:
                    setattr(ns, a.dest, a.default)
            elif n == "*" or n == "+":
                take = max(avail, 0)
                if n == "+" and take == 0:
                    continue
                vals = positional[k:k + take]
                if len(vals) == 0:
                    setattr(ns, a.dest, a.default if a.default is not None else [])
                else:
                    self._store(ns, a, vals, seen)
                k += take
            else:
                cnt = int(n)
                if len(positional) - k >= cnt:
                    self._store(ns, a, positional[k:k + cnt], seen)
                    k += cnt
        # Sub-commands take the rest.
        for sp in self.subparsers:
            if k < len(positional):
                cmd = positional[k]
                found = -1
                for j in range(len(sp.names)):
                    if sp.names[j] == cmd:
                        found = j
                if found < 0:
                    shown = ", ".join(repr(n) for n in sp.names)
                    self.error("argument " + self._sub_metavar(sp) + ": invalid choice: " + repr(cmd) + " (choose from " + shown + ")")
                if sp.dest is not None:
                    setattr(ns, sp.dest, cmd)
                rest = sub_args
                k = len(positional)
                sub_ns, sub_extras = sp.parsers[found].parse_known_args(rest, ns)
                ns = sub_ns
                extras = sub_extras
            elif sp.required:
                self.error("the following arguments are required: " + self._sub_metavar(sp))
        while k < len(positional):
            extras.append(positional[k])
            k += 1
        # What is required and missing.
        missing = []
        for a in self.actions:
            if a.required and a not in seen:
                if len(a.option_strings) == 0 and (a.nargs == "*" or a.nargs == "?"):
                    continue
                missing.append(self._name(a))
        if len(missing) > 0:
            self.error("the following arguments are required: " + ", ".join(missing))
        # Mutually exclusive groups.
        for g in self.groups:
            if not g.exclusive:
                continue
            used = [a for a in seen if a.group == g.index]
            names = []
            for a in used:
                if self._name(a) not in names:
                    names.append(self._name(a))
            if len(names) > 1:
                self.error("argument " + names[1] + ": not allowed with argument " + names[0])
            if g.required and len(names) == 0:
                opts = [self._name(a) for a in self.actions if a.group == g.index]
                self.error("one of the arguments " + " ".join(opts) + " is required")
        return ns, extras


def _shown(shown: dict[str, str], part):
    if part in shown:
        return shown[part]
    return part


def _get_lines(parts, indent, text_width, prefix_len, shown: dict[str, str]):
    """CPython's usage line filler: `parts` joined with spaces, each line
    starting with `indent` (the first after the `usage: ` prefix when
    `prefix_len` is not -1)."""
    lines = []
    line = []
    line_len = prefix_len - 1 if prefix_len >= 0 else len(indent) - 1
    first = True
    for part in parts:
        if line_len + 1 + len(part) > text_width and len(line) > 0:
            lines.append(("" if first and prefix_len >= 0 else indent) + " ".join(line))
            first = False
            line = []
            line_len = len(indent) - 1
        line.append(_shown(shown, part))
        line_len += len(part) + 1
    if len(line) > 0:
        lines.append(("" if first and prefix_len >= 0 else indent) + " ".join(line))
    return lines


def _wrap(text, width):
    words = text.split()
    lines = []
    cur = ""
    for w in words:
        if len(cur) == 0:
            cur = w
        elif len(cur) + 1 + len(w) <= width:
            cur = cur + " " + w
        else:
            lines.append(cur)
            cur = w
    lines.append(cur)
    return lines


def _is_number(text):
    t = text[1:] if text.startswith("-") else text
    if len(t) == 0:
        return False
    dot = False
    for ch in t:
        if ch == ".":
            if dot:
                return False
            dot = True
        elif ch < "0" or ch > "9":
            return False
    return True
