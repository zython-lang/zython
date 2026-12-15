import sys
nombre = sys.argv[1]
n = int(sys.argv[2])
for i in range(n):
    print("hijo", nombre, i)
if nombre == "dos":
    linea = sys.stdin.readline()
    print("lei:", linea.strip())
