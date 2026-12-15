import math
import math.plot as plt

x = math.linspace(0.0, 2.0 * math.pi, 200)
plt.plot(x, math.sin(x), label="sin(x)")
plt.plot(x, math.cos(x), "--", label="cos(x)")
plt.title("Funciones trigonométricas")
plt.xlabel("x")
plt.ylabel("y")
plt.grid(True)
plt.legend()
plt.savefig("t01.png")
plt.savefig("t01.svg")
print("ok")
