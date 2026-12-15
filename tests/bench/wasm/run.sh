#!/usr/bin/env bash
# Zython contra Zig escrito a mano, en nativo y en WebAssembly (Node).
#   tests/bench/wasm/run.sh
# El mejor de 3. Las dos versiones se compilan con las mismas opciones que usa
# `zy build`: ReleaseFast, LTO, y en WASM SIMD128.
set -u
here=$(cd "$(dirname "$0")" && pwd)
root="$here/../../.."
zy="$root/zig-out/bin/zy"
b="$here/.build"
mkdir -p "$b"
mcpu="generic+simd128+bulk_memory+nontrapping_fptoint+sign_ext"

mejor() {
  local m=999999
  for _ in 1 2 3; do
    local s e t
    s=$(date +%s%N); "$@" > /dev/null 2>&1; e=$(date +%s%N)
    t=$(( (e - s) / 1000000 ))
    [ "$t" -lt "$m" ] && m=$t
  done
  echo "$m"
}

printf "%-14s %9s %9s %6s   %9s %9s %6s\n" programa zig-nat zy-nat zy/zig zig-wasm zy-wasm zy/zig
for n in nbody spectral_norm; do
  zig build-exe -OReleaseFast -flto -fstrip -femit-bin="$b/$n.zig" "$here/$n.zig" 2>/dev/null
  zig build-exe -OReleaseFast -flto -fstrip -target wasm32-wasi -mcpu=$mcpu -femit-bin="$b/$n.zig.wasm" "$here/$n.zig" 2>/dev/null
  ( cd "$b" && "$zy" build "$root/tests/bench/clasicos/$n.py" > /dev/null && cp zy-out/program "$n.zy" )
  ( cd "$b" && "$zy" build "$root/tests/bench/clasicos/$n.py" --target wasi > /dev/null && cp zy-out/program.wasm "$n.zy.wasm" && cp zy-out/run_wasi.mjs . )
  zn=$(mejor "$b/$n.zig")
  yn=$(mejor "$b/$n.zy")
  zw=$(mejor node --no-warnings "$b/run_wasi.mjs" "$b/$n.zig.wasm")
  yw=$(mejor node --no-warnings "$b/run_wasi.mjs" "$b/$n.zy.wasm")
  printf "%-14s %8sms %8sms %6s   %8sms %8sms %6s\n" "$n" "$zn" "$yn" \
    "$(awk "BEGIN{printf \"%.2f\", $yn/$zn}")" "$zw" "$yw" "$(awk "BEGIN{printf \"%.2f\", $yw/$zw}")"
done
