# FFI, tercera parte: un array de `math` pasado a C como `ptr` va sin copia
# (C escribe en el mismo buffer que ve el programa). Es lo que necesita un
# motor de juegos para subir vértices a la GPU. Una vista no contigua se pasa
# como una copia contigua.
import math


def c_memset(p: ptr, c: i32, n: u64) -> ptr:
    "extern: memset"
    return p


def c_memcpy(dst: ptr, src: ptr, n: u64) -> ptr:
    "extern: memcpy"
    return dst


def main():
    v = math.array([1.0, 2.0, 3.0, 4.0], dtype=math.float32)
    c_memset(v, 0, 8)
    print(v)

    a = math.arange(6, dtype=math.int32)
    b = math.zeros(6, dtype=math.int32)
    c_memcpy(b, a, 24)
    print(b)

    m = math.ones((3, 4), dtype=math.float32)
    c_memset(m, 0, 16)
    print(m[0], m[1])

    img = math.full((2, 3), 7, dtype=math.uint8)
    c_memset(img, 255, 3)
    print(img)

    # 100k llamadas sobre un buffer grande: sin copias, es instantáneo.
    big = math.zeros(1000000, dtype=math.float32)
    for i in range(100000):
        c_memset(big, 0, 4)
    print(big.sum())


main()
