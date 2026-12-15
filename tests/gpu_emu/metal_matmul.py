"""El núcleo MSL de `a @ b` (rt_metal.zig, `matmul_src`) en la CPU: bloques de
16×16 hilos reales con barreras de verdad, contra el triple bucle. La suma
va en el mismo orden, así que tiene que dar lo mismo bit a bit."""
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
zig = open(os.path.join(HERE, "..", "..", "src", "codegen", "rt_metal.zig")).read()
m = re.search(r"pub const matmul_src =\n((?:\s*\\\\.*\n)+)", zig)
src = "\n".join(re.sub(r"^\s*\\\\", "", l) for l in m.group(1).splitlines())
driver = r'''
#include <cstdio>
#include <cstdlib>
#include <cstring>
int main() {
  const unsigned M = 37, N = 45, K = 29;
  float *A = new float[M * K], *B = new float[K * N], *C = new float[M * N], *R = new float[M * N];
  srand(3);
  for (unsigned i = 0; i < M * K; i++) A[i] = (rand() % 2001 - 1000) / 37.0f;
  for (unsigned i = 0; i < K * N; i++) B[i] = (rand() % 2001 - 1000) / 53.0f;
  for (unsigned r = 0; r < M; r++) for (unsigned c = 0; c < N; c++) {
    float s = 0.0f;
    for (unsigned l = 0; l < K; l++) s += A[r * K + l] * B[l * N + c];
    R[r * N + c] = s;
  }
  memset(C, 0, sizeof(float) * M * N);
  for (unsigned gy = 0; gy < (M + 15) / 16; gy++) for (unsigned gx = 0; gx < (N + 15) / 16; gx++)
    zy_run_block(0, 256, [=] { unsigned t = threadIdx.x; zy_matmul(A, B, C, M, N, K, uint2{gx, gy}, uint2{t % 16, t / 16}); });
  int bad = memcmp(C, R, sizeof(float) * M * N) != 0;
  printf("metal_matmul: %s\n", bad ? "distinto" : "igual");
  return bad;
}
'''
d = tempfile.mkdtemp()
cpp = os.path.join(d, "mm.cpp")
open(cpp, "w").write(src + "\n" + driver)
exe = os.path.join(d, "mm")
r = subprocess.run(["clang++", "-std=c++20", "-O1", "-ffp-contract=off", "-Wno-unknown-attributes", "-I", HERE, "-I",
                    os.path.join(HERE, "msl_include"), "-include", os.path.join(HERE, "metal_cpu_prelude.h"), cpp, "-o", exe, "-lpthread"],
                   capture_output=True, text=True)
if r.returncode != 0:
    print("### FAIL metal_matmul (compilar)\n" + r.stderr[:1500])
    sys.exit(1)
r = subprocess.run([exe], capture_output=True, text=True, timeout=120)
print(r.stdout.strip())
sys.exit(r.returncode)
