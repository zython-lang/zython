import shlex
from shlex import split, quote, join

print(split("a 'b c' \"d e\" f\\ g"))
print(split("x # comment", comments=True), split("a=b c", posix=False))
print(quote("simple"), quote("has space"), quote("it's"), quote(""))
print(join(["ls", "-l", "a b"]))
lx = shlex.shlex("foo = 'bar baz' ; qux", posix=True)
lx.whitespace_split = False
print(list(lx))
s = shlex.shlex("a,b c", punctuation_chars=",")
print(list(s))
try:
    split("'unterminated")
except ValueError as e:
    print("ValueError", e)
