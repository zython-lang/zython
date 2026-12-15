import string
print(string.ascii_letters, string.digits, string.hexdigits, string.octdigits)
print(repr(string.punctuation), repr(string.whitespace), len(string.printable))
print(string.capwords("hello   wORLD  foo-bar"), string.capwords("a_b c", "_"))
t = string.Template("$who likes ${what}s and $$5; $who")
print(t.substitute(who="Tom", what="apple"))
print(t.safe_substitute(who="Ann"))
print(t.get_identifiers(), t.is_valid())
try:
    t.substitute(who="x")
except KeyError as e:
    print("KeyError", e)
try:
    string.Template("$").substitute()
except ValueError as e:
    print("ValueError", e)
print(string.Template("${a}${b}").substitute({"a": 1}, b=2))
class MyT(string.Template):
    delimiter = "%"
    idpattern = r"[a-z]+"
print(MyT("%x-%y %%").substitute(x=1, y=2))
f = string.Formatter()
print(f.format("{0} {name:>6} {1!r} {0:05d}", 7, "s", name="n"))
print(f.vformat("{a[1]} {b.real}", (), {"a": [1, 2], "b": 3}))
print(list(f.parse("ab{0!r:>5}cd{}")))
print(f.get_field("a.real", (), {"a": 5}))
class UF(string.Formatter):
    def get_value(self, key, args, kwargs):
        return key if isinstance(key, int) else "<" + key + ">"
print(UF().format("{0}{x}"))
