# gettext with a .mo catalog built here, plural forms, contexts, fallbacks;
# linecache and the module functions without catalogs.
import gettext
import linecache
import os
import struct
import tempfile


def build_mo(entries):
    """A little-endian .mo file from (msgid, msgstr) byte pairs."""
    entries = sorted(entries)
    n = len(entries)
    ids = b""
    strs = b""
    id_tab = []
    str_tab = []
    for k, v in entries:
        id_tab.append((len(k), len(ids)))
        ids += k + b"\0"
        str_tab.append((len(v), len(strs)))
        strs += v + b"\0"
    start_ids = 7 * 4 + 16 * n
    start_strs = start_ids + len(ids)
    out = struct.pack("<7I", 0x950412de, 0, n, 7 * 4, 7 * 4 + 8 * n, 0, 0)
    for ln, off in id_tab:
        out += struct.pack("<2I", ln, start_ids + off)
    for ln, off in str_tab:
        out += struct.pack("<2I", ln, start_strs + off)
    return out + ids + strs


header = (b"Content-Type: text/plain; charset=UTF-8\n"
          b"Plural-Forms: nplurals=3; plural=(n%10==1 && n%100!=11 ? 0 : "
          b"n%10>=2 && n%10<=4 && (n%100<10 || n%100>=20) ? 1 : 2);\n")
entries = [
    (b"", header),
    (b"hello", "привет".encode()),
    (b"file\0files", "файл\0файла\0файлов".encode()),
    (b"menu\x04open", "открыть".encode()),
]
d = tempfile.mkdtemp()
os.makedirs(os.path.join(d, "ru", "LC_MESSAGES"))
mo = os.path.join(d, "ru", "LC_MESSAGES", "app.mo")
with open(mo, "wb") as f:
    f.write(build_mo(entries))

print(gettext.find("app", d, ["ru"]) == mo, gettext.find("app", d, ["de"]))
t = gettext.translation("app", d, ["ru"])
print(t.gettext("hello"), t.gettext("missing"))
for n in (1, 2, 5, 11, 21, 22, 25):
    print(n, t.ngettext("file", "files", n))
print(t.pgettext("menu", "open"), t.pgettext("menu", "close"))
print(t.info()["content-type"], t.charset())
nt = gettext.translation("app", d, ["de"], fallback=True)
print(type(nt).__name__, nt.gettext("hello"), nt.ngettext("a", "as", 1), nt.ngettext("a", "as", 3))
try:
    gettext.translation("app", d, ["de"])
except FileNotFoundError as e:
    print("FileNotFoundError", e.args[1])
gettext.bindtextdomain("app", d)
print(gettext.dgettext("app", "hello"), gettext.dgettext("other", "hello"))
print(gettext.textdomain(), gettext.gettext("x"), gettext.ngettext("one", "many", 2))

f = gettext.c2py("n != 1")
print(f(1), f(2), f(0))
g = gettext.c2py("n==1 ? 0 : n==2 ? 1 : n<7 ? 2 : 3")
print([g(i) for i in range(1, 9)])
for bad in ("n +", "(n", "n ** 2", "x"):
    try:
        gettext.c2py(bad)
    except ValueError as e:
        print("ValueError", e)

src = os.path.join(d, "m.py")
with open(src, "w") as f:
    f.write("a = 1\nb = 2\nc = 3")
print(repr(linecache.getline(src, 2)), repr(linecache.getline(src, 3)), repr(linecache.getline(src, 9)))
print(len(linecache.getlines(src)), src in linecache.cache)
linecache.checkcache(src)
print(src in linecache.cache)
linecache.clearcache()
print(len(linecache.cache), repr(linecache.getline("/no/such/file", 1)))
