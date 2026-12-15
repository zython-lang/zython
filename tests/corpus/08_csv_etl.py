"""An ETL job over CSV: extract rows from several "files" (in memory), clean
and validate them, join with a lookup table, aggregate by month and region,
detect anomalies, and load the result as CSV and JSON.
"""
import csv
import io
import json
from collections import defaultdict, OrderedDict
from datetime import date, datetime
from itertools import groupby
from operator import itemgetter

SALES_JAN = """order_id,date,customer,region,product,qty,unit_price
1001,2026-01-03,ACME Corp,north,widget,10,2.50
1002,2026-01-05,Globex,south,gadget,3,19.99
1003,2026-01-05,Initech,north,widget,,2.50
1004,2026-01-11,Umbrella,east,gizmo,7,7.25
1005,2026-01-17,ACME Corp,north,gadget,1,19.99
1006,2026-01-30,Hooli,west,widget,100,2.40
1007,2026-01-31,"Vandelay, Inc.",east,gizmo,2,7.25
"""

SALES_FEB = """order_id;date;customer;region;product;qty;unit_price
2001;03/02/2026;Globex;south;widget;12;2.5
2002;04/02/2026;Initech;NORTH;gadget;2;19,99
2003;10/02/2026;Hooli;west;gizmo;-3;7.25
2004;15/02/2026;Umbrella;east;widget;8;2.50
2005;28/02/2026;ACME Corp;north;gizmo;5;7.25
2006;29/02/2026;Globex;south;gadget;1;19.99
2007;28/02/2026;Stark Ind.;moon;widget;4;2.50
"""

PRODUCTS = """sku,name,category,cost
widget,Widget,parts,1.10
gadget,Gadget,devices,11.00
gizmo,Gizmo,devices,3.30
"""

REGIONS = {"north": "Northern", "south": "Southern", "east": "Eastern", "west": "Western"}


class RowError(ValueError):
    def __init__(self, source, line, msg):
        super().__init__(f"{source}:{line}: {msg}")
        self.source = source
        self.line = line


def parse_date(text):
    for fmt in ("%Y-%m-%d", "%d/%m/%Y"):
        try:
            return datetime.strptime(text, fmt).date()
        except ValueError:
            pass
    raise ValueError(f"unrecognized date {text!r}")


def parse_number(text):
    text = text.strip().replace(",", ".")
    if not text:
        raise ValueError("missing number")
    return float(text)


def extract(source, text):
    dialect = csv.Sniffer().sniff(text.splitlines()[0], delimiters=",;")
    reader = csv.DictReader(io.StringIO(text), dialect=dialect)
    for k, row in enumerate(reader, start=2):
        yield source, k, row


def transform(rows, products, errors):
    for source, line, row in rows:
        try:
            region = row["region"].strip().lower()
            if region not in REGIONS:
                raise RowError(source, line, f"unknown region {row['region']!r}")
            qty = parse_number(row["qty"])
            if qty <= 0 or qty != int(qty):
                raise RowError(source, line, f"bad quantity {row['qty']!r}")
            price = parse_number(row["unit_price"])
            when = parse_date(row["date"])
            product = products[row["product"]]
        except RowError as e:
            errors.append(str(e))
            continue
        except (ValueError, KeyError) as e:
            errors.append(f"{source}:{line}: {e}")
            continue
        revenue = round(qty * price, 2)
        yield {
            "order": int(row["order_id"]),
            "date": when,
            "month": when.strftime("%Y-%m"),
            "customer": " ".join(row["customer"].split()),
            "region": REGIONS[region],
            "product": product["name"],
            "category": product["category"],
            "qty": int(qty),
            "revenue": revenue,
            "margin": round(revenue - qty * product["cost"], 2),
        }


def aggregate(records):
    key = itemgetter("month", "region")
    out = []
    for (month, region), group in groupby(sorted(records, key=key), key=key):
        group = list(group)
        out.append(OrderedDict([
            ("month", month),
            ("region", region),
            ("orders", len(group)),
            ("units", sum(r["qty"] for r in group)),
            ("revenue", round(sum(r["revenue"] for r in group), 2)),
            ("margin", round(sum(r["margin"] for r in group), 2)),
            ("top_customer", max(group, key=lambda r: (r["revenue"], r["customer"]))["customer"]),
        ]))
    return out


def anomalies(records, factor=3.0):
    by_product = defaultdict(list)
    for r in records:
        by_product[r["product"]].append(r)
    flagged = []
    for product, rs in sorted(by_product.items()):
        qtys = sorted(r["qty"] for r in rs)
        med = qtys[len(qtys) // 2]
        for r in rs:
            if r["qty"] > factor * med:
                flagged.append(f"order {r['order']}: {r['qty']} x {product} (median {med})")
    return flagged


def load_csv(rows):
    buf = io.StringIO()
    writer = csv.DictWriter(buf, fieldnames=list(rows[0].keys()), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    return buf.getvalue()


def main():
    products = {r["sku"]: {"name": r["name"], "category": r["category"], "cost": float(r["cost"])}
                for r in csv.DictReader(io.StringIO(PRODUCTS))}
    errors = []
    rows = list(extract("sales_jan.csv", SALES_JAN)) + list(extract("sales_feb.csv", SALES_FEB))
    records = list(transform(iter(rows), products, errors))
    print(f"extracted {len(rows)} rows, loaded {len(records)}, rejected {len(errors)}")
    for e in errors:
        print("  rejected:", e)
    summary = aggregate(records)
    print(load_csv(summary), end="")
    by_category = defaultdict(float)
    for r in records:
        by_category[r["category"]] += r["revenue"]
    print("by category:", {k: round(v, 2) for k, v in sorted(by_category.items())})
    print("anomalies:", anomalies(records))
    customers = sorted({r["customer"] for r in records})
    print("customers:", customers)
    first = min(records, key=lambda r: r["date"])
    print("first order:", first["order"], first["date"].isoformat(), first["date"].strftime("%A"))
    days = (max(r["date"] for r in records) - first["date"]).days
    print("days covered:", days, "weekday counts:",
          sorted(defaultdict(int, {d: sum(1 for r in records if r["date"].weekday() == d) for d in range(7)}).items()))
    payload = json.dumps({"summary": summary, "errors": len(errors),
                          "generated": date(2026, 3, 1).isoformat()}, indent=1)
    data = json.loads(payload)
    print("json:", len(payload), "bytes,", data["summary"][0]["month"], data["summary"][-1]["region"])


if __name__ == "__main__":
    main()
