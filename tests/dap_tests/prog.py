def area(w, h):
    s = w * h
    return s

def main():
    total = 0
    for i in range(3):
        total += area(i, 2)
    print("total", total)

main()
