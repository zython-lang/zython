#!/usr/bin/env bash
# CUDA sin GPU de NVIDIA:
#  1. `zig build gpu-emu`: los núcleos (LLVM IR → PTX con `zig cc`, y el mismo
#     núcleo emulado en la CPU) contra el resultado esperado.
#  2. Programas con arrays de `math` compilados con `zy` y ejecutados contra
#     un driver de CUDA simulado (mock_cuda.zig → libcuda.so.1): el camino
#     entero de rt_cuda.zig (cargar el PTX, reservar, copiar, lanzar, traer)
#     tiene que dar lo mismo que la CPU (ZY_GPU=0).
set -u
here=$(cd "$(dirname "$0")" && pwd)
root="$here/../.."
zy="${ZY:-$root/zig-out/bin/zy}"
fail=0; pass=0
(cd "$root" && zig build gpu-emu) > /tmp/zy-gpu-emu.log 2>&1 && pass=$((pass+1)) || { echo "### FAIL gpu-emu"; tail -5 /tmp/zy-gpu-emu.log; fail=$((fail+1)); }

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
zig build-lib -dynamic -OReleaseSafe -lc -femit-bin="$work/libcuda.so.1" "$here/mock_cuda.zig" > "$work/mock.log" 2>&1 || { echo "### FAIL mock_cuda (build)"; cat "$work/mock.log"; exit 1; }
cp "$work/libcuda.so.1" "$work/libcublas.so.12"
for f in "$here"/t*.py; do
  n=$(basename "$f" .py)
  d="$work/$n"; mkdir -p "$d"; cp "$f" "$d/p.py"; cd "$d" || exit 1
  if ! ZY_CUDA_HOST_IR=1 "$zy" build p.py > b.log 2>&1; then echo "### FAIL $n (build)"; tail -3 b.log; fail=$((fail+1)); continue; fi
  # Sin núcleos propios (solo `a @ b`), la biblioteca de la CPU no hace falta.
  if [ -s zy-out/kernels_host.ll ]; then
    zig cc -shared -fPIC -O2 zy-out/kernels_host.ll -o host.so -lm 2> cc.log || { echo "### FAIL $n (host.ll)"; head -3 cc.log; fail=$((fail+1)); continue; }
  else printf 'void zy_nada(void){}\n' > nada.c && zig cc -shared -fPIC nada.c -o host.so; fi
  (ulimit -v 3000000; ZY_GPU=0 timeout 60 ./zy-out/program > cpu.out 2>&1)
  (ulimit -v 3000000; LD_LIBRARY_PATH="$work" ZY_MOCK_CUDA_HOST="$d/host.so" ZY_MOCK_CUDA_LOG="$d/cuda.log" ZY_MOCK_CUDA_F64=1 ZY_GPU_BACKEND=cuda ZY_GPU=1 timeout 120 ./zy-out/program > gpu.out 2>&1)
  lanz=$(grep -c "cuLaunchKernel:\|sgemm " cuda.log 2>/dev/null); lanz=${lanz:-0}
  if ! cmp -s cpu.out gpu.out; then echo "### FAIL $n (CUDA simulado != CPU)"; diff cpu.out gpu.out | head -6; fail=$((fail+1))
  elif [ "$lanz" -eq 0 ]; then echo "### FAIL $n (no kernel was launched)"; head -5 cuda.log; fail=$((fail+1))
  elif grep -q "no es PTX\|no está\|fuera\|inesperada\|inválidos\|traspuestas" cuda.log; then echo "### FAIL $n"; grep "no es PTX\|no está\|fuera\|inesperada" cuda.log | head -3; fail=$((fail+1))
  else pass=$((pass+1)); fi
  cd "$work"
done
# ROCm/HIP: el texto C++ de los núcleos (kernels.hip) contra un ROCm simulado
# (mock_hip.zig: hiprtc lo compila de verdad para la CPU con hilos reales).
# Además compila para GPU de AMD de verdad (clang en modo HIP, varias
# arquitecturas) y la segunda ejecución no recompila (caché).
zig build-lib -dynamic -OReleaseSafe -lc -femit-bin="$work/libamdhip64.so" "$here/mock_hip.zig" > "$work/mockh.log" 2>&1 &&
  cp "$work/libamdhip64.so" "$work/libhiprtc.so" && cp "$work/libamdhip64.so" "$work/librocblas.so" || { echo "### FAIL mock_hip (build)"; cat "$work/mockh.log"; exit 1; }
for f in "$here"/t*.py; do
  n=$(basename "$f" .py)
  d="$work/$n"; cd "$d" || continue
  if command -v clang >/dev/null && [ -s zy-out/kernels.hip ]; then
    for arch in gfx906 gfx90a gfx1030 gfx1100 gfx942; do
      clang -x hip --cuda-device-only -nogpuinc -nogpulib --offload-arch=$arch -fms-extensions -include "$here/hip_dev_prelude.h" -O2 -S zy-out/kernels.hip -o "k_$arch.s" 2> hipcc.log ||
        { echo "### FAIL $n (HIP for $arch)"; head -3 hipcc.log; fail=$((fail+1)); }
    done
  fi
  mkdir -p hipdir cache
  for vuelta in 1 2; do
    (ulimit -v 4000000; LD_LIBRARY_PATH="$work" XDG_CACHE_HOME="$d/cache" ZY_MOCK_HIP_PRELUDE="$here/hip_cpu_prelude.h" ZY_MOCK_HIP_DIR="$d/hipdir" ZY_MOCK_HIP_LOG="$d/hip.log" ZY_GPU_BACKEND=hip ZY_GPU=1 timeout 300 ./zy-out/program > hip$vuelta.out 2>&1)
  done
  comp=$(grep -c "hiprtcCompileProgram$" hip.log 2>/dev/null); comp=${comp:-0}
  lanz=$(grep -c "hipModuleLaunchKernel:\|sgemm " hip.log 2>/dev/null); lanz=${lanz:-0}
  # Sin texto HIP (solo `a @ b`) no hay nada que compilar.
  if [ ! -s zy-out/kernels.hip ]; then comp=1; fi
  if ! cmp -s cpu.out hip1.out || ! cmp -s cpu.out hip2.out; then echo "### FAIL $n (simulated HIP != CPU)"; diff cpu.out hip1.out | head -6; fail=$((fail+1))
  elif [ "$lanz" -eq 0 ]; then echo "### FAIL $n (HIP: no kernel was launched)"; head -5 hip.log; fail=$((fail+1))
  elif [ "$comp" -ne 1 ]; then echo "### FAIL $n (HIP: $comp compilations; the second run should come from the cache)"; fail=$((fail+1))
  elif grep -q "no está\|fuera\|inesperada\|falló\|inválidos\|traspuestas" hip.log; then echo "### FAIL $n (HIP)"; grep "no está\|fuera\|inesperada\|falló" hip.log | head -3; fail=$((fail+1))
  else pass=$((pass+1)); fi
  cd "$work"
done
# Metal: el texto MSL de cada programa frente al HIP (ya comprobado), en la
# CPU y bit a bit; y el runtime (rt_metal.zig) y los de CUDA/HIP para Windows
# tienen que compilar (compilación cruzada: aquí no hay Mac).
for f in "$here"/t*.py; do
  n=$(basename "$f" .py)
  d="$work/$n"; cd "$d" || continue
  if command -v clang++ >/dev/null && [ -s zy-out/kernels.hip ]; then
    if timeout 600 python3 "$here/metal_vs_hip.py" zy-out > mvh.log 2>&1; then pass=$((pass+1))
    else echo "### FAIL $n (Metal vs HIP)"; tail -5 mvh.log; fail=$((fail+1)); fi
  fi
  for t in macos-arm windows; do
    if "$zy" build p.py --target $t > x_$t.log 2>&1; then pass=$((pass+1))
    else echo "### FAIL $n (build for $t)"; grep -m3 error x_$t.log; fail=$((fail+1)); fi
  done
  cd "$work"
done
# El núcleo MSL de `a @ b` (rt_metal.zig) en la CPU, bit a bit con el triple bucle.
if command -v clang++ >/dev/null; then
  if timeout 300 python3 "$here/metal_matmul.py" > "$work/mm.log" 2>&1; then pass=$((pass+1))
  else echo "### FAIL metal_matmul"; cat "$work/mm.log"; fail=$((fail+1)); fi
fi
echo "gpu_emu: $pass passed, $fail failed"
[ $fail -eq 0 ]
