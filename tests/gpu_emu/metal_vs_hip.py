"""Los núcleos MSL (Metal) de un programa frente a los HIP del mismo programa,
en la CPU: mismas entradas, salida idéntica bit a bit.

    python3 metal_vs_hip.py <zy-out>

Los HIP ya se comprueban de punta a punta contra la CPU (ROCm simulado);
aquí, que el texto Metal diga lo mismo. Los dos se compilan con clang++ y su
preludio (hilos reales por hilo de GPU y barreras de verdad) y se ejecutan
bloque a bloque con un envoltorio `<núcleo>_emu` (parámetros como en
`cuLaunchKernel`: un array de punteros a cada valor).
"""
import ctypes
import os
import random
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = sys.argv[1]


def sigs(src, dialect):
    """{núcleo: [(tipo_valor, nombre)]} en el orden de los parámetros."""
    res = {}
    pat = r'extern "C" __global__ void (\w+)\(([^)]*)\)' if dialect == "hip" else r"kernel void (\w+)\(([^{]*)\) \{"
    for name, params in re.findall(pat, src):
        # Hand-written kernels are compiled here too, and run against the
        # CPU through CUDA and HIP (t05).
        if name.startswith("zybench") or name.startswith("zyck"):
            continue
        ps = []
        for decl in params.split(", "):
            decl = re.sub(r"\[\[[^\]]*\]\]", "", decl).replace("__restrict__", "").strip()
            decl = re.sub(r"\b(device|constant)\b", "", decl).strip()
            ty, nm = decl.rsplit(" ", 1)
            if nm in ("tid", "bid", "bdim"):
                continue
            ty = ty.strip().rstrip("&").strip()
            ps.append(("unsigned" if ty == "uint" else ty, nm))
        res[name] = ps
    return res


def wrappers(sg, dialect):
    out = []
    for name, ps in sg.items():
        out.append('extern "C" void %s_emu(void** p, unsigned bid, unsigned bdim) {' % name)
        for j, (ty, _) in enumerate(ps):
            out.append("  %s v%d = *(%s*)p[%d];" % (ty, j, ty, j))
        args = ", ".join("v%d" % j for j in range(len(ps)))
        extra = ", threadIdx.x, blockIdx.x, blockDim.x" if dialect == "metal" else ""
        out.append("  zy_run_block(bid, bdim, [=] { %s(%s%s); });" % (name, args, extra))
        out.append("}")
    return "\n".join(out) + "\n"


def build(dialect):
    src = open(os.path.join(OUT, "kernels." + ("hip" if dialect == "hip" else "metal"))).read()
    sg = sigs(src, dialect)
    cpp = os.path.join(OUT, "cmp_%s.cpp" % dialect)
    so = os.path.join(OUT, "cmp_%s.so" % dialect)
    with open(cpp, "w") as f:
        f.write(src + "\n" + wrappers(sg, dialect))
    prelude = "hip_cpu_prelude.h" if dialect == "hip" else "metal_cpu_prelude.h"
    cmd = ["clang++", "-std=c++20", "-O1", "-shared", "-fPIC", "-Wno-unknown-attributes", "-I", HERE,
           "-I", os.path.join(HERE, "msl_include"), "-include", os.path.join(HERE, prelude), cpp, "-o", so, "-lpthread"]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        print("### FAIL compilar %s:\n%s" % (dialect, r.stderr[:2000]))
        sys.exit(1)
    return ctypes.CDLL(so), sg


CT = {"float": ctypes.c_float, "double": ctypes.c_double, "int": ctypes.c_int, "unsigned": ctypes.c_uint, "uint": ctypes.c_uint}


def run(lib, name, ps, data, n, base):
    """Ejecuta el núcleo sobre copias de `data`; devuelve los bytes de out."""
    holders = []
    elem = CT[ps[0][0].replace("*", "").strip()]
    out = (elem * n)()
    arrays = [out] + [(elem * n)(*vals) for vals in data["arrays"]]
    vals = []
    ai = 0
    si = 0
    for ty, nm in ps:
        if "*" in ty:
            h = ctypes.c_void_p(ctypes.addressof(arrays[ai]))
            ai += 1
        elif nm == "n":
            h = ctypes.c_uint(n)
        elif nm == "base":
            h = ctypes.c_uint(base)
        else:
            h = elem(data["scalars"][si])
            si += 1
        holders.append(h)
        vals.append(ctypes.cast(ctypes.pointer(h), ctypes.c_void_p))
    p = (ctypes.c_void_p * len(vals))(*[v.value for v in vals])
    f = getattr(lib, name + "_emu")
    f.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_uint]
    blocks = (n - base + 255) // 256
    for b in range(blocks):
        f(p, b, 256)
    return bytes(out)


hip, sh = build("hip")
msl, sm = build("metal")
random.seed(7)
n, base = 1000, 256
comunes = [k for k in sm if k in sh]
fail = 0
for name in comunes:
    ps = sh[name]
    if [t for t, _ in ps] != [t for t, _ in sm[name]]:
        print("### FAIL %s: firmas distintas %s / %s" % (name, ps, sm[name]))
        fail += 1
        continue
    is_int = ps[0][0].startswith("int")
    na = sum(1 for t, nm in ps[1:] if "*" in t)
    ns = sum(1 for t, nm in ps if "*" not in t and nm not in ("n", "base"))
    gen = (lambda: random.randint(-2**31, 2**31 - 1)) if is_int else (lambda: random.uniform(-10, 10))
    data = {"arrays": [[gen() for _ in range(n)] for _ in range(na)], "scalars": [gen() for _ in range(ns)]}
    a = run(hip, name, ps, data, n, base)
    b = run(msl, name, sm[name], data, n, base)
    if a != b:
        print("### FAIL %s: Metal y HIP no dan lo mismo" % name)
        fail += 1
print("metal_vs_hip: %d núcleos comparados, %d mal" % (len(comunes), fail))
# Only hand-written kernels (compiled above, run through CUDA and HIP):
# nothing to compare is fine then.
solo_propios = "zyck" in open(os.path.join(OUT, "kernels.metal")).read()
sys.exit(1 if fail or (not comunes and not solo_propios) else 0)
