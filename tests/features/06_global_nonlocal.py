# global and nonlocal
counter = 0
def inc():
    global counter
    counter += 1
    return counter

def outer():
    n = 0
    def bump():
        nonlocal n
        n += 10
        return n
    bump(); bump()
    return n

def make():
    total = 0
    def add(v):
        nonlocal total
        total += v
        return total
    return add

inc(); inc()
print(counter, outer())
a = make()
a(1); a(2)
print(a(3))
def newglobal():
    global created
    created = "yes"
newglobal()
print(created)
