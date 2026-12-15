# goose bench "blur" (bench/cpp/blur.cpp, variant 0): 16 passes of a 3x3
# binomial blur over a W x W image of bytes (bytearray, flat indexing).
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


PASSES = 16


def blur(src, dst, w):
    for y in range(1, w - 1):
        for x in range(1, w - 1):
            i = y * w + x
            s = (src[i - w - 1] + src[i - w] * 2 + src[i - w + 1]
                 + src[i - 1] * 2 + src[i] * 4 + src[i + 1] * 2
                 + src[i + w - 1] + src[i + w] * 2 + src[i + w + 1])
            dst[i] = s >> 4


def main(w):
    a = bytearray(w * w)
    b = bytearray(w * w)
    r = 12345
    for i in range(w * w):
        r = xs_next(r)
        a[i] = r % 256
    for _ in range(PASSES // 2):
        blur(a, b, w)
        blur(b, a, w)
    print(w)
    print(sum(a))


main(int(sys.argv[1]) if len(sys.argv) > 1 else 1024)
