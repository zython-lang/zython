"""Inventory manager: a command-line program with subcommands, a JSON store,
dataclasses, validation errors and reports.

Run as a script it replays a fixed session of commands against a temporary
store and prints what each would show, so its output is deterministic.
"""
import argparse
import json
import os
import sys
import tempfile
from dataclasses import dataclass, field, asdict
from typing import Optional


class InventoryError(Exception):
    """Something the user asked for that cannot be done."""


class NotFound(InventoryError):
    def __init__(self, sku):
        super().__init__(f"no item with SKU {sku!r}")
        self.sku = sku


@dataclass
class Item:
    sku: str
    name: str
    quantity: int = 0
    price_cents: int = 0
    tags: list = field(default_factory=list)
    supplier: Optional[str] = None

    def value_cents(self):
        return self.quantity * self.price_cents

    def matches(self, word):
        word = word.lower()
        return (word in self.name.lower() or word in self.sku.lower()
                or any(word == t.lower() for t in self.tags))


def money(cents):
    sign = "-" if cents < 0 else ""
    cents = abs(cents)
    return f"{sign}${cents // 100:,}.{cents % 100:02d}"


def parse_price(text):
    text = text.strip().lstrip("$")
    if not text:
        raise InventoryError("empty price")
    if text.count(".") > 1:
        raise InventoryError(f"bad price {text!r}")
    whole, _, frac = text.partition(".")
    if not whole.replace(",", "").isdigit() or (frac and not frac.isdigit()):
        raise InventoryError(f"bad price {text!r}")
    frac = (frac + "00")[:2]
    return int(whole.replace(",", "")) * 100 + int(frac)


class Store:
    def __init__(self, path):
        self.path = path
        self.items = {}
        self.log = []

    def load(self):
        if not os.path.exists(self.path):
            return
        with open(self.path) as f:
            data = json.load(f)
        for raw in data.get("items", []):
            item = Item(**raw)
            self.items[item.sku] = item
        self.log = list(data.get("log", []))

    def save(self):
        data = {
            "items": [asdict(i) for i in sorted(self.items.values(), key=lambda i: i.sku)],
            "log": self.log[-50:],
        }
        tmp = self.path + ".tmp"
        with open(tmp, "w") as f:
            json.dump(data, f, indent=2, sort_keys=True)
        os.replace(tmp, self.path)

    def get(self, sku):
        try:
            return self.items[sku]
        except KeyError:
            raise NotFound(sku) from None

    def add(self, sku, name, quantity, price_cents, tags, supplier):
        if sku in self.items:
            raise InventoryError(f"SKU {sku!r} already exists")
        if quantity < 0:
            raise InventoryError("quantity cannot be negative")
        self.items[sku] = Item(sku, name, quantity, price_cents, sorted(set(tags)), supplier)
        self.log.append(f"add {sku} {quantity}")
        return self.items[sku]

    def adjust(self, sku, delta):
        item = self.get(sku)
        if item.quantity + delta < 0:
            raise InventoryError(f"only {item.quantity} of {sku} in stock, cannot remove {-delta}")
        item.quantity += delta
        self.log.append(f"adjust {sku} {delta:+d}")
        return item

    def remove(self, sku):
        item = self.get(sku)
        del self.items[sku]
        self.log.append(f"remove {sku}")
        return item

    def search(self, word):
        return [i for i in sorted(self.items.values(), key=lambda i: i.sku) if i.matches(word)]

    def low_stock(self, threshold):
        return sorted((i for i in self.items.values() if i.quantity <= threshold),
                      key=lambda i: (i.quantity, i.sku))

    def by_supplier(self):
        groups = {}
        for item in self.items.values():
            groups.setdefault(item.supplier or "(none)", []).append(item)
        return {k: sorted(v, key=lambda i: i.sku) for k, v in sorted(groups.items())}


def table(rows, headers):
    widths = [len(h) for h in headers]
    for row in rows:
        for k, cell in enumerate(row):
            widths[k] = max(widths[k], len(cell))
    line = "  ".join(h.ljust(w) for h, w in zip(headers, widths))
    out = [line, "  ".join("-" * w for w in widths)]
    for row in rows:
        out.append("  ".join(c.rjust(w) if c[:1] in "$0123456789-" else c.ljust(w)
                             for c, w in zip(row, widths)))
    return "\n".join(out)


def build_parser():
    p = argparse.ArgumentParser(prog="inv", description="Keep track of stock.")
    sub = p.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("add", help="add an item")
    a.add_argument("sku")
    a.add_argument("name")
    a.add_argument("--qty", type=int, default=0)
    a.add_argument("--price", default="0")
    a.add_argument("--tag", action="append", default=[])
    a.add_argument("--supplier")
    m = sub.add_parser("move", help="add or remove stock")
    m.add_argument("sku")
    m.add_argument("delta", type=int)
    r = sub.add_parser("rm", help="remove an item")
    r.add_argument("sku")
    s = sub.add_parser("find", help="search")
    s.add_argument("word")
    sub.add_parser("list", help="every item")
    low = sub.add_parser("low", help="items at or below a level")
    low.add_argument("--below", type=int, default=5)
    sub.add_parser("report", help="value by supplier")
    return p


def run(store, argv, out):
    args = build_parser().parse_args(argv)
    if args.cmd == "add":
        item = store.add(args.sku, args.name, args.qty, parse_price(args.price), args.tag, args.supplier)
        out.append(f"added {item.sku}: {item.name} x{item.quantity} at {money(item.price_cents)}")
    elif args.cmd == "move":
        item = store.adjust(args.sku, args.delta)
        out.append(f"{item.sku} now {item.quantity}")
    elif args.cmd == "rm":
        item = store.remove(args.sku)
        out.append(f"removed {item.sku} ({item.name})")
    elif args.cmd == "find":
        found = store.search(args.word)
        out.append(f"{len(found)} match(es) for {args.word!r}: " + ", ".join(i.sku for i in found))
    elif args.cmd == "list":
        rows = [[i.sku, i.name, str(i.quantity), money(i.price_cents), money(i.value_cents())]
                for i in sorted(store.items.values(), key=lambda i: i.sku)]
        out.append(table(rows, ["SKU", "Name", "Qty", "Price", "Value"]))
    elif args.cmd == "low":
        items = store.low_stock(args.below)
        out.append("low stock: " + (", ".join(f"{i.sku}={i.quantity}" for i in items) or "none"))
    elif args.cmd == "report":
        total = 0
        for supplier, items in store.by_supplier().items():
            value = sum(i.value_cents() for i in items)
            total += value
            out.append(f"{supplier:<12} {len(items):>2} item(s) {money(value):>12}")
        out.append(f"{'total':<12} {len(store.items):>2} item(s) {money(total):>12}")
    store.save()


SESSION = [
    "add A-100 'Steel bolt M6' --qty 250 --price 0.12 --tag hardware --tag bolt --supplier Acme",
    "add A-101 'Steel nut M6' --qty 400 --price 0.05 --tag hardware --supplier Acme",
    "add B-200 'Oak plank 2m' --qty 12 --price 18.50 --tag wood --supplier Woody",
    "add C-300 'Wood glue' --qty 3 --price 7.99 --tag glue --tag wood",
    "add C-301 'Sandpaper 120' --qty 40 --price 1,000.5",
    "add A-100 'Duplicate' --qty 1",
    "move B-200 -5",
    "move C-300 -4",
    "move Z-999 3",
    "add D-1 'Bad price' --price 1.2.3",
    "find wood",
    "find m6",
    "low --below 10",
    "list",
    "rm A-101",
    "report",
]


def split_command(line):
    words, cur, quote = [], "", None
    for ch in line:
        if quote:
            if ch == quote:
                quote = None
            else:
                cur += ch
        elif ch in "'\"":
            quote = ch
        elif ch == " ":
            if cur:
                words.append(cur)
                cur = ""
        else:
            cur += ch
    if cur:
        words.append(cur)
    return words


def main():
    folder = tempfile.mkdtemp()
    path = os.path.join(folder, "inventory.json")
    for line in SESSION:
        store = Store(path)
        store.load()
        out = []
        print(f"$ inv {line}")
        try:
            run(store, split_command(line), out)
        except NotFound as e:
            print(f"error: {e} (did you mean one of {sorted(store.items)[:3]}?)")
        except InventoryError as e:
            print(f"error: {e}")
        for text in out:
            print(text)
    store = Store(path)
    store.load()
    print("log:", "; ".join(store.log))
    with open(path) as f:
        print("store size:", len(json.load(f)["items"]), "items")
    os.remove(path)
    os.rmdir(folder)
    return 0


if __name__ == "__main__":
    sys.exit(main())
