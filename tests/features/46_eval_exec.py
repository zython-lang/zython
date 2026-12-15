# eval and exec over the program's names
x = 10
y = 3
print(eval("x + y * 2"), eval("[i * x for i in range(3)]"), eval("'a' * y"))
print(eval("x", {"x": 99}), eval("a + b", {}, {"a": 1, "b": 2}))
exec("z = x * y")
print(z)
ns = {}
exec("def sq(n): return n * n\nr = sq(7)", ns)
print(ns["r"], ns["sq"](3))
exec("for i in range(3):\n    y += i")
print(y)
code = compile("x * 2", "<s>", "eval")
print(eval(code))
def f():
    loc = 5
    return eval("loc + x")
print(f())
try:
    eval("1 +")
except SyntaxError:
    print("SyntaxError")
try:
    eval("undefined_name")
except NameError:
    print("NameError")
print(eval("lambda a: a + x")(1), eval(" 3 ") + 1)
