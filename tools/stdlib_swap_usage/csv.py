import csv, io
buf = io.StringIO()
w = csv.writer(buf)
w.writerow(["a", "b,c", 'q"q', "", None, 1, 2.5])
w.writerows([["x", "y\nz"], [], [""]])
print(repr(buf.getvalue()))
for text, kw in (("a,b,c\r\n1,2,3\r\n", {}), ('"a,1","b""q"\n', {}), ("a;b\n", {"delimiter": ";"}),
                 ("x|'y|z'|\n", {"delimiter": "|", "quotechar": "'"}), ('a, b\n', {"skipinitialspace": True}),
                 ('1,2.5,"3"\n', {"quoting": csv.QUOTE_NONNUMERIC}), ("a\\,b,c\n", {"escapechar": "\\"}),
                 ("\n\n", {}), ('"unterminated\n', {}), ('"a"x,b\n', {"strict": True})):
    try:
        print(list(csv.reader(io.StringIO(text), **kw)))
    except csv.Error as e:
        print("Error", e)
print(csv.list_dialects(), csv.QUOTE_ALL, csv.__version__)
class pipe(csv.Dialect):
    delimiter = "|"
    quotechar = '"'
    lineterminator = "\n"
    quoting = csv.QUOTE_MINIMAL
csv.register_dialect("pipe", pipe)
print(sorted(csv.list_dialects()), csv.get_dialect("pipe").delimiter)
b2 = io.StringIO()
csv.writer(b2, dialect="pipe").writerow(["a|b", "c"])
print(repr(b2.getvalue()))
csv.unregister_dialect("pipe")
try:
    csv.get_dialect("pipe")
except csv.Error as e:
    print("Error", e)
r = csv.DictReader(io.StringIO("name,age\nann,30\nbob,25\n"))
print(r.fieldnames, [dict(row) for row in r], r.line_num)
r2 = csv.DictReader(io.StringIO("1,2\n3\n"), fieldnames=["a", "b"], restval="-")
print(list(r2))
out = io.StringIO()
dw = csv.DictWriter(out, fieldnames=["x", "y"], extrasaction="ignore")
dw.writeheader()
dw.writerow({"x": 1, "y": 2, "z": 3})
dw.writerows([{"x": "a"}])
print(repr(out.getvalue()))
try:
    csv.DictWriter(io.StringIO(), ["x"]).writerow({"q": 1})
except ValueError as e:
    print("ValueError", e)
sn = csv.Sniffer()
sample = "a;b;c\n1;2;3\n4;5;6\n"
d = sn.sniff(sample)
print(repr(d.delimiter), sn.has_header(sample))
print(csv.excel.delimiter, csv.excel_tab.delimiter, csv.unix_dialect.quoting)
try:
    csv.reader(5)
except TypeError as e:
    print("TypeError", e)
