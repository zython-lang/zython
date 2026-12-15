import math

# Las funciones vectorizadas contra math.* (libm), elemento a elemento: error
# relativo de pocos ULP en todo el rango.
x = math.concatenate([math.linspace(-20.0, 20.0, 4001), math.linspace(-1e5, 1e5, 999),
                    math.array([0.0, -0.0, 1e-300, 1e-10, 709.0, -740.0, 3e6, -7e8, math.pi, math.pi / 2])])


def worst(vals, ref):
    w = 0.0
    for i in range(len(vals)):
        a = vals[i]
        b = ref[i]
        if b != b:
            if a == a:
                return 1.0
            continue
        d = abs(a - b)
        s = max(abs(b), 1e-300)
        if d / s > w and d > 1e-300:
            w = d / s
    return w


print("sin", worst(math.sin(x), [math.sin(float(v)) for v in x]) < 1e-14)
print("cos", worst(math.cos(x), [math.cos(float(v)) for v in x]) < 1e-14)
print("tan", worst(math.tan(x), [math.tan(float(v)) for v in x]) < 1e-14)
print("atan", worst(math.arctan(x), [math.atan(float(v)) for v in x]) < 1e-14)
xs = x[math.abs(x) < 700.0]
ref = [math.exp(float(v)) for v in xs]
print("exp", worst(math.exp(xs), ref) < 1e-14)
xp = math.abs(x) + 1e-300
ref = [math.log(float(v)) for v in xp]
print("log", worst(math.log(xp), ref) < 1e-14)
ref = [math.log10(float(v)) for v in xp]
print("log10", worst(math.log10(xp), ref) < 1e-14)
ref = [math.sqrt(float(v)) for v in xp]
print("sqrt", worst(math.sqrt(xp), ref) < 1e-15)
print(math.exp(math.array([-1000.0, 1000.0, 0.0, math.nan])))
print(math.log(math.array([0.0, -1.0, math.inf, math.nan, 1.0])))
print(math.sin(math.array([math.inf, math.nan, 0.0])))
print(math.sin(math.pi), math.cos(math.pi), math.exp(1.0), math.log(10.0))
