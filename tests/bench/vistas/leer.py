# Leer archivos enteros y usar su contenido: contar líneas y palabras de un
# registro grande, varias veces (como un analizador de registros). Con Zython,
# `f.read()` puede ser una vista de la caché de páginas con semántica de
# instantánea (docs/INVESTIGACION_BYPASS.md, S1); ZY_VISTAS=0 la apaga.
import os
import time

RUTA = os.path.expanduser("~/.cache/zy_vistas_bench.log")


def preparar():
    if os.path.exists(RUTA) and os.path.getsize(RUTA) > 50_000_000:
        return
    with open(RUTA, "w") as f:
        for i in range(700000):
            f.write("2026-09-23 12:00:%02d INFO peticion %d atendida en %d ms\n" % (i % 60, i, i % 97))


def contar(ruta: str) -> int:
    with open(ruta) as f:
        data = f.read()
    return data.count("\n") + data.count("ERROR")


def main():
    preparar()
    contar(RUTA)
    t0 = time.perf_counter()
    total = 0
    for _ in range(20):
        total += contar(RUTA)
    t1 = time.perf_counter()
    print(total)
    print("por lectura:", round((t1 - t0) / 20 * 1000, 2), "ms")


main()
