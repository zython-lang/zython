#!/usr/bin/env bash
# Compila los núcleos fijos de la GPU a SPIR-V y los escribe como palabras en
# ../rt_gpu_kernels.zig (lo incrusta el runtime). Solo al desarrollar.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out="$here/../rt_gpu_kernels.zig"
{
  echo "// ---- Núcleos fijos de la GPU (rt_gpu_kernels.zig) ----"
  echo "// GENERADO por src/codegen/gpu/gen.sh desde los .comp de ese directorio."
  echo "// No editar a mano."
} > "$out"
# Los núcleos de medida (f32 y f64) salen del emisor propio (spirv_gen.zig).
(cd "$here" && zig run ../spirv_gen.zig)
for f in "$here"/*.comp "$here"/bench32.spv "$here"/bench64.spv; do
  case "$f" in
    *.comp) n=$(basename "$f" .comp); glslc --target-env=vulkan1.2 -O "$f" -o "$here/$n.spv" ;;
    *) n=$(basename "$f" .spv) ;;
  esac
  spirv-val --target-env vulkan1.2 "$here/$n.spv"
  python3 - "$here/$n.spv" "$n" >> "$out" <<'PY'
import sys, struct
data = open(sys.argv[1], "rb").read()
words = struct.unpack("<%dI" % (len(data) // 4), data)
print("const __zy_gpu_k_%s = [_]u32{" % sys.argv[2])
for i in range(0, len(words), 8):
    print("    " + ", ".join("0x%08x" % w for w in words[i:i+8]) + ",")
print("};")
PY
  rm -f "$here/$n.spv"
done
