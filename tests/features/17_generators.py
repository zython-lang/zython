# generators: yield from, send, close, yield inside try/with
def gen():
    try:
        x = yield 1
        print("got", x)
        y = yield 2
        print("got", y)
    finally:
        print("cleanup")
g = gen()
print(next(g), g.send("a"))
g.close()
def inner():
    yield 1
    yield 2
    return "r"
def outer():
    r = yield from inner()
    print("inner returned", r)
    yield 3
print(list(outer()))
class CM:
    def __enter__(self): print("in"); return self
    def __exit__(self, *a): print("out")
def withgen():
    with CM():
        yield "x"
        yield "y"
print(list(withgen()))
def catcher():
    while True:
        try:
            yield
        except ValueError:
            print("caught")
c = catcher(); next(c); c.throw(ValueError); c.close()
print(sum(i * i for i in range(5)))
