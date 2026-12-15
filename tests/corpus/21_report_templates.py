"""Invoices and reports from templates: string.Template with safe
substitution, format specs (alignment, padding, thousands, percentages,
signs), textwrap for paragraphs, a small template language with loops and
conditions implemented with re, and dates with calendar.
"""
import calendar
import re
import textwrap
from dataclasses import dataclass
from datetime import date, timedelta
from string import Template


@dataclass
class Line:
    description: str
    qty: int
    unit: float
    tax: float = 0.22


@dataclass
class Invoice:
    number: int
    customer: str
    issued: date
    lines: list
    discount: float = 0.0
    notes: str = ""

    @property
    def due(self):
        return self.issued + timedelta(days=30)

    def subtotal(self):
        return sum(l.qty * l.unit for l in self.lines)

    def taxes(self):
        return sum(l.qty * l.unit * l.tax for l in self.lines) * (1 - self.discount)

    def total(self):
        return self.subtotal() * (1 - self.discount) + self.taxes()


HEADER = Template("""\
INVOICE #$number                                   issued $issued
Bill to: $customer
Due: $due ($weekday)
""")


def render_invoice(inv):
    out = [HEADER.substitute(number=f"{inv.number:06d}", issued=inv.issued.isoformat(), customer=inv.customer,
                             due=inv.due.strftime("%d %b %Y"), weekday=calendar.day_name[inv.due.weekday()])]
    out.append(f"{'Description':<28}{'Qty':>5}{'Unit':>11}{'Amount':>13}")
    out.append("-" * 57)
    for l in inv.lines:
        desc = textwrap.shorten(l.description, width=27, placeholder="...")
        out.append(f"{desc:<28}{l.qty:>5}{l.unit:>11,.2f}{l.qty * l.unit:>13,.2f}")
    out.append("-" * 57)
    out.append(f"{'Subtotal':>44}{inv.subtotal():>13,.2f}")
    if inv.discount:
        out.append(f"{'Discount ' + format(inv.discount, '.0%'):>44}{-inv.subtotal() * inv.discount:>+13,.2f}")
    out.append(f"{'Taxes':>44}{inv.taxes():>13,.2f}")
    out.append(f"{'TOTAL':>44}{inv.total():>13,.2f}")
    if inv.notes:
        out.append("")
        out.extend(textwrap.wrap(inv.notes, width=57, initial_indent="Note: ", subsequent_indent="      "))
    return "\n".join(out)


TOKEN = re.compile(r"\{\{\s*(.+?)\s*\}\}|\{%\s*(.+?)\s*%\}")


def compile_template(text):
    """Turns `{{ expr }}`, `{% for x in xs %}`, `{% if c %}`, `{% else %}`,
    `{% end %}` into a tree."""
    root = []
    stack = [("root", root)]
    pos = 0
    for m in TOKEN.finditer(text):
        if m.start() > pos:
            stack[-1][1].append(("text", text[pos:m.start()]))
        pos = m.end()
        if m.group(1):
            stack[-1][1].append(("expr", m.group(1)))
            continue
        tag = m.group(2)
        if tag.startswith("for "):
            var, _, seq = tag[4:].partition(" in ")
            node = ("for", var.strip(), seq.strip(), [])
            stack[-1][1].append(node)
            stack.append(("for", node[3]))
        elif tag.startswith("if "):
            node = ("if", tag[3:], [], [])
            stack[-1][1].append(node)
            stack.append(("if", node[2]))
            stack[-1] = ("if", node[2], node)
        elif tag == "else":
            node = stack[-1][2]
            stack[-1] = ("else", node[3])
        elif tag == "end":
            stack.pop()
        else:
            raise SyntaxError(f"unknown tag {tag!r}")
    stack[-1][1].append(("text", text[pos:]))
    if len(stack) != 1:
        raise SyntaxError("unclosed block")
    return root


def lookup(expr, ctx):
    name, *filters = [p.strip() for p in expr.split("|")]
    value = ctx
    for part in name.split("."):
        value = value[part] if isinstance(value, dict) else getattr(value, part)
    for f in filters:
        if f == "upper":
            value = str(value).upper()
        elif f == "money":
            value = f"${value:,.2f}"
        elif f == "len":
            value = len(value)
        elif f.startswith("pad"):
            value = str(value).ljust(int(f[3:]))
    return value


def run(tree, ctx):
    out = []
    for node in tree:
        if node[0] == "text":
            out.append(node[1])
        elif node[0] == "expr":
            out.append(str(lookup(node[1], ctx)))
        elif node[0] == "for":
            for k, item in enumerate(lookup(node[2], ctx)):
                out.append(run(node[3], {**ctx, node[1]: item, "loop": {"index": k + 1}}))
        elif node[0] == "if":
            out.append(run(node[2] if lookup(node[1], ctx) else node[3], ctx))
    return "".join(out)


SUMMARY = """Customer report for {{ name | upper }}
{% for inv in invoices %}  {{ loop.index }}. #{{ inv.number }} {{ inv.customer | pad12 }} {{ inv.amount | money }}{% if inv.paid %} paid{% else %} OPEN{% end %}
{% end %}Total invoices: {{ invoices | len }}
"""


def main():
    inv = Invoice(42, "Vandelay Industries", date(2026, 2, 27), [
        Line("Latex gloves, box of 100 (powder free, size L)", 12, 9.5),
        Line("Import/export consulting", 3, 1250.0, tax=0.0),
        Line("Shipping", 1, 87.4),
    ], discount=0.05, notes="Payment by bank transfer only. Late payments incur a 1.5% monthly fee as agreed in the framework contract.")
    print(render_invoice(inv))
    print()
    t = Template("Dear $name, your balance is $$${amount}. ${missing}")
    print(t.safe_substitute(name="Kramer", amount="1,234.50"))
    try:
        t.substitute(name="Kramer")
    except KeyError as e:
        print("missing key:", e)
    data = {"name": "Q1", "invoices": [
        {"number": 7, "customer": "Pendant", "amount": 1500.0, "paid": True},
        {"number": 8, "customer": "Kenny Rogers", "amount": 89.99, "paid": False},
        {"number": 9, "customer": "Monk's", "amount": 12345.678, "paid": True},
    ]}
    print(run(compile_template(SUMMARY), data), end="")
    try:
        compile_template("{% for x in y %} never closed")
    except SyntaxError as e:
        print("template error:", e)
    for spec, value in [("^20", "centered"), ("*>10", 42), ("+.3e", 12345.678), ("08.3f", -3.14159),
                        ("#x", 255), ("#o", 8), ("b", 10), (",d", 10 ** 9), ("_", 2 ** 20), (".1%", 0.4567), ("=+9.2f", 5.5)]:
        print(f"{spec!r:>10}: [{format(value, spec)}]")
    cal = calendar.TextCalendar(firstweekday=0).formatmonth(2026, 2)
    print(cal.rstrip())
    print("leap years 2000-2030:", calendar.leapdays(2000, 2031), [y for y in range(2020, 2031) if calendar.isleap(y)])
    print(textwrap.indent(textwrap.dedent("""\
        first
          second
        third"""), "> ", lambda line: not line.startswith("  ")))


if __name__ == "__main__":
    main()
