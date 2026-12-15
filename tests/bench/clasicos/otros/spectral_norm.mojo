# spectral-norm: el mismo algoritmo que ../spectral_norm.py, con tipos.
from std.math import sqrt


def eval_a(i: Int, j: Int) -> Float64:
    return 1.0 / Float64((i + j) * (i + j + 1) // 2 + i + 1)


def mul_av(v: List[Float64], mut out: List[Float64]):
    var n = len(v)
    for i in range(n):
        var s = 0.0
        for j in range(n):
            s += eval_a(i, j) * v[j]
        out[i] = s


def mul_atv(v: List[Float64], mut out: List[Float64]):
    var n = len(v)
    for i in range(n):
        var s = 0.0
        for j in range(n):
            s += eval_a(j, i) * v[j]
        out[i] = s


def mul_atav(v: List[Float64], mut out: List[Float64], mut tmp: List[Float64]):
    mul_av(v, tmp)
    mul_atv(tmp, out)


def fmt9(x: Float64) -> String:
    var m = Int(x * 1e9 + 0.5)
    var frac = String(m % 1_000_000_000)
    while frac.byte_length() < 9:
        frac = "0" + frac
    return String(m // 1_000_000_000) + "." + frac


def main():
    var n = 2000
    var u = List[Float64](length=n, fill=1.0)
    var v = List[Float64](length=n, fill=0.0)
    var tmp = List[Float64](length=n, fill=0.0)
    for _ in range(10):
        mul_atav(u, v, tmp)
        mul_atav(v, u, tmp)
    var vbv = 0.0
    var vv = 0.0
    for i in range(n):
        vbv += u[i] * v[i]
        vv += v[i] * v[i]
    print(fmt9(sqrt(vbv / vv)))
