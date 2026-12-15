def greet(name: str) -> str:
    return f"hello, {name}"


for who in ["world", "Zython"]:
    print(greet(who))
