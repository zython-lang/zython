counter = 0

@export
def add(a: int, b: int) -> int:
    global counter
    counter += 1
    return a + b

@export
def hyp(x: float, y: float) -> float:
    return (x * x + y * y) ** 0.5

@export
def greet(name: str) -> str:
    return "hello, " + name.upper() + "!"

@export
def calls() -> int:
    return counter

@export
def fib(n: int) -> int:
    a, b = 0, 1
    for _ in range(n):
        a, b = b, a + b
    return a

if __name__ == "__main__":
    print("not when imported")
