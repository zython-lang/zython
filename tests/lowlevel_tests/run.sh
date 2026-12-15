#!/usr/bin/env bash
# What only compiled code can do (`zython.lowlevel.asm`, `addr`, `@par`): each
# program against its `.expected` output. `*_x86_64.zy` only on x86-64.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1
pass=0; fail=0
arch=$(uname -m)
for f in "$here"/*.zy; do
  n=$(basename "$f" .zy)
  if [ $# -ge 1 ]; then case "$n" in $1*) ;; *) continue;; esac; fi
  case "$n" in *_x86_64) [ "$arch" = x86_64 ] || continue;; esac
  case "$n" in
    *_core_build)
      # Zython Core: it has to build for every architecture.
      : > zy.out
      for a in aarch64 riscv64 x86_64; do
        if "$zy" build --target "$a-freestanding" "$f" > build.log 2>&1; then echo "built $a" >> zy.out; else echo "FAILED $a" >> zy.out; head -5 build.log >> zy.out; fi
      done ;;
    *_kernel_qemu_riscv64)
      # OpenSBI (QEMU's default firmware) starts the ELF at 0x80200000.
      command -v qemu-system-riscv64 > /dev/null || continue
      cp "$here/$n.ld" kernel.ld; printf 'project = "t"\nlinker_script = "kernel.ld"\n' > build.zy
      "$zy" build --target riscv64-freestanding "$f" > build.log 2>&1 || { echo "### FAIL $n (build)"; head -5 build.log; fail=$((fail+1)); rm -f build.zy kernel.ld; continue; }
      rm -f build.zy kernel.ld
      timeout 30 qemu-system-riscv64 -machine virt -m 256 -nographic -no-reboot -bios default -kernel zy-out/program </dev/null 2>&1 |
        tr -d '\r' | grep -a '^zython\|^tick\|^timer' > zy.out ;;
    *_kernel_qemu_aarch64)
      fw=/usr/share/edk2/aarch64/QEMU_EFI.fd
      command -v qemu-system-aarch64 > /dev/null && [ -f "$fw" ] || continue
      "$zy" build --target aarch64-uefi "$f" > build.log 2>&1 || { echo "### FAIL $n (build)"; head -5 build.log; fail=$((fail+1)); continue; }
      rm -rf esp; mkdir -p esp/EFI/BOOT; cp zy-out/BOOTAA64.EFI esp/EFI/BOOT/; : > serial.txt
      timeout 60 qemu-system-aarch64 -machine virt,gic-version=2 -cpu cortex-a72 -m 512 -display none -no-reboot -monitor none \
        -bios "$fw" -drive format=raw,file=fat:rw:esp -net none -serial file:serial.txt > /dev/null 2>&1
      tr -d '\033\r' < serial.txt | sed 's/\[[0-9;]*[A-Za-z]//g' | grep -a '^zython\|^tick\|^timer' > zy.out ;;
    *_kernel_qemu)
      # A kernel: what it writes on the serial port while QEMU runs it.
      ovmf=/usr/share/edk2/x64/OVMF_CODE.4m.fd
      command -v qemu-system-x86_64 > /dev/null && [ -f "$ovmf" ] || continue
      "$zy" build --target x86_64-uefi "$f" > build.log 2>&1 || { echo "### FAIL $n (build)"; head -5 build.log; fail=$((fail+1)); continue; }
      rm -rf esp; mkdir -p esp/EFI/BOOT; cp zy-out/BOOTX64.EFI esp/EFI/BOOT/
      cp /usr/share/edk2/x64/OVMF_VARS.4m.fd vars.fd; : > serial.txt
      timeout 30 qemu-system-x86_64 -machine q35 -m 256 -display none -no-reboot -monitor none \
        -drive if=pflash,format=raw,readonly=on,file="$ovmf" -drive if=pflash,format=raw,file=vars.fd \
        -drive format=raw,file=fat:rw:esp -net none -serial file:serial.txt > /dev/null 2>&1
      tr -d '\033\r' < serial.txt | sed 's/\[[0-9;]*[A-Za-z]//g' | grep -a '^zython\|^tick\|^timer' > zy.out ;;
    *_uefi_qemu)
      # Booted for real: QEMU with OVMF, the application on a FAT disk.
      ovmf=/usr/share/edk2/x64/OVMF_CODE.4m.fd
      command -v qemu-system-x86_64 > /dev/null && [ -f "$ovmf" ] || continue
      "$zy" build --target x86_64-uefi "$f" > build.log 2>&1 || { echo "### FAIL $n (build)"; head -5 build.log; fail=$((fail+1)); continue; }
      rm -rf esp; mkdir -p esp/EFI/BOOT; cp zy-out/BOOTX64.EFI esp/EFI/BOOT/
      cp /usr/share/edk2/x64/OVMF_VARS.4m.fd vars.fd
      timeout 60 qemu-system-x86_64 -machine q35 -m 256 -nographic -no-reboot \
        -drive if=pflash,format=raw,readonly=on,file="$ovmf" -drive if=pflash,format=raw,file=vars.fd \
        -drive format=raw,file=fat:rw:esp -net none </dev/null 2>&1 | tr -d '\033\r' | sed 's/\[[0-9;]*[A-Za-z]//g' |
        awk '/starting Boot0002/{on=1; next} /BdsDxe/{on=0} on' | grep -av '^$' > zy.out ;;
    *_uefi_build)
      # UEFI applications: built for both, and recognised as such.
      : > zy.out
      for t in x86_64-uefi aarch64-uefi; do
        if "$zy" build --target "$t" "$f" > build.log 2>&1; then
          e=$(ls zy-out/*.EFI -t | head -1); echo "$t $(file -b "$e" | cut -d, -f1-2)" >> zy.out
        else echo "FAILED $t" >> zy.out; head -5 build.log >> zy.out; fi
        rm -f zy-out/*.EFI
      done ;;
    *_core_*_error)
      # A program Zython Core rejects: the first line of the error.
      if "$zy" build --target x86_64-freestanding "$f" > build.log 2>&1; then echo "built (expected an error)" > zy.out; else head -1 build.log | sed "s|$here/||" > zy.out; fi ;;
    *_error)
      # A program the compiler rejects: the first line of each error (the
      # program's parts are separated by `# ---` lines, each built alone).
      : > zy.out
      awk -v d="$work" 'BEGIN{n=0; f=d"/part0.py"} /^# ---/{n++; f=d"/part"n".py"; next} {print > f}' "$f"
      for part in "$work"/part*.py; do
        if "$zy" build "$part" > build.log 2>&1; then echo "built (expected an error)" >> zy.out; else head -1 build.log | sed "s|$work/||" >> zy.out; fi
      done
      rm -f "$work"/part*.py ;;
    *_core_irq_x86_64)
      # Interrupt handlers need ring 0: built, and their stubs counted.
      "$zy" build --target x86_64-freestanding "$f" > build.log 2>&1 || { echo "### FAIL $n (build)"; head -5 build.log; fail=$((fail+1)); continue; }
      echo "iretq $(objdump -d zy-out/program | grep -c iretq)" > zy.out ;;
    *_core_x86_64)
      # A linker script next to the program: build.zy names it.
      if [ -f "$here/$n.ld" ]; then cp "$here/$n.ld" kernel.ld; printf 'project = "t"\nlinker_script = "kernel.ld"\n' > build.zy; fi
      "$zy" build --target x86_64-freestanding "$f" > build.log 2>&1 || { echo "### FAIL $n (build)"; head -5 build.log; fail=$((fail+1)); rm -f build.zy kernel.ld; continue; }
      timeout 60 ./zy-out/program > zy.out 2>&1; echo "exit=$?" >> zy.out
      if [ -f kernel.ld ]; then readelf -SW zy-out/program | awk '{for (i = 1; i <= NF; i++) if ($i == ".text.boot") print $i, $(i + 2)}' >> zy.out; rm -f build.zy kernel.ld; fi ;;
    *_traceback)
      # What a program that fails prints: the traceback, without this
      # folder's path.
      "$zy" build "$f" > build.log 2>&1 || { echo "### FAIL $n (build)"; head -5 build.log; fail=$((fail+1)); continue; }
      timeout 60 ./zy-out/program 2>&1 | sed "s|$here/||" > zy.out ;;
    *)
      "$zy" build "$f" > build.log 2>&1 || { echo "### FAIL $n (build)"; head -5 build.log; fail=$((fail+1)); continue; }
      timeout 60 ./zy-out/program > zy.out 2>&1 ;;
  esac
  if cmp -s "$here/$n.expected" zy.out; then pass=$((pass+1)); else
    fail=$((fail+1)); echo "### FAIL $n"; diff "$here/$n.expected" zy.out | head -8; [ -n "${ZY_KEEP:-}" ] && cp zy.out "$ZY_KEEP/$n.out"
  fi
done
echo "PASS=$pass FAIL=$fail"
[ $fail -eq 0 ]
