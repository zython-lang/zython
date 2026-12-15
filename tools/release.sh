#!/usr/bin/env bash
# Builds the release packages of Zython:
#
#     tools/release.sh 0.1.1
#     tools/release.sh 0.1.1 --out dist/releases/0.1.1 --site ../WebSite/zython-site-dist
#
# Cross-compiles `zy` for every platform (one after another: in parallel they
# exhaust memory), packs `bin/zy` + `stdlib/` + the license files into
# `<out>/` (tar.gz; zip on Windows) and writes `SHA256SUMS`.
#
# If a website directory is given (`--site <dir>`, `$ZYTHON_SITE_DIR`, or an
# auto-detected sibling `WebSite/zython-site-dist` when not running in CI), it
# also copies the archives + `SHA256SUMS` to `<site>/releases/<version>/`,
# updates `releases/latest` and `releases/latest.json`, and fills the download
# table of `releases/index.html`.
set -euo pipefail

ver="${1:?usage: tools/release.sh <version> [--out <dir>] [--site <site-dir>]}"
shift || true

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/dist/releases/$ver"
site="${ZYTHON_SITE_DIR:-}"
no_site=0

while [ $# -gt 0 ]; do
  case "$1" in
    --out)  out="${2:?--out requires a path}"; shift 2 ;;
    --site) site="${2:?--site requires a path}"; shift 2 ;;
    --no-site) no_site=1; shift ;;
    *) echo "tools/release.sh: unknown option: $1" >&2; exit 2 ;;
  esac
done

# Auto-detect sibling website folder locally (skipped in CI or with --no-site).
if [ "$no_site" -eq 0 ] && [ -z "$site" ] && [ -z "${GITHUB_ACTIONS:-}" ]; then
  for cand in \
    "$root/zython-site-dist" \
    "$root/../WebSite/zython-site-dist" \
    "$root/../../WebSite/zython-site-dist"
  do
    if [ -d "$cand" ] && [ -f "$cand/releases/index.html" ]; then
      site="$(cd "$cand" && pwd)"
      break
    fi
  done
fi

# Zython's Zig (./build.sh sets it up in ~/.zython/zig); otherwise the one on PATH.
ZIG="${ZY_ZIG:-$HOME/.zython/zig/zig}"
[ -x "$ZIG" ] || ZIG="$(command -v zig)" || { echo "tools/release.sh: run ./build.sh first" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"
rm -f "$out"/zy-* "$out/SHA256SUMS"

# platform: Zig target triple, name in the package
plats=(
  "x86_64-linux-musl  linux-x86_64"
  "aarch64-linux-musl linux-aarch64"
  "x86_64-macos       macos-x86_64"
  "aarch64-macos      macos-aarch64"
  "x86_64-windows-gnu windows-x86_64"
)

for p in "${plats[@]}"; do
  read -r triple name <<< "$p"
  echo "== $name ($triple)"
  pre="$work/$name"
  (cd "$root" && "$ZIG" build -Doptimize=ReleaseFast -Dtarget="$triple" --prefix "$pre")
  # The standard library, without its tests or anything built locally.
  mkdir -p "$pre/stdlib"
  (cd "$root/stdlib" && tar --exclude='tests' --exclude='zy-out' --exclude='.zig-cache' \
    --exclude='__pycache__' --exclude='*.pyc' --exclude='*.pyo' --exclude='*.o' --exclude='*.a' --exclude='build' -cf - .) |
    (cd "$pre/stdlib" && tar -xf -)
  cp "$root/LICENSE" "$root/THIRD_PARTY_NOTICES.md" "$pre/"
  if [[ $name == windows-* ]]; then
    (cd "$pre" && zip -qr "$out/zy-$ver-$name.zip" bin stdlib LICENSE THIRD_PARTY_NOTICES.md)
  else
    chmod +x "$pre/bin/zy"
    tar -C "$pre" -czf "$out/zy-$ver-$name.tar.gz" bin stdlib LICENSE THIRD_PARTY_NOTICES.md
  fi
done

(cd "$out" && sha256sum zy-* > SHA256SUMS)
cat "$out/SHA256SUMS"

if [ -n "$site" ]; then
  echo "== syncing website: $site"
  site_out="$site/releases/$ver"
  mkdir -p "$site_out"
  rm -f "$site_out"/zy-* "$site_out/SHA256SUMS"
  cp "$out"/zy-* "$out/SHA256SUMS" "$site_out/"

  # Pointer to the latest published release (read by `zy upgrade`, install.sh and install.ps1).
  printf '%s\n' "$ver" > "$site/releases/latest"
  printf '{"version":"%s","tag":"v%s"}\n' "$ver" "$ver" > "$site/releases/latest.json"

  # The download table of the releases page.
  python3 - "$site/releases/index.html" "$site_out/SHA256SUMS" "$ver" <<'EOF'
import re, sys
page, sums, ver = sys.argv[1:4]
sha = {}
for line in open(sums):
    h, f = line.split()
    sha[f] = h
rows = {
    "Linux x86-64": "linux-x86_64", "Linux aarch64": "linux-aarch64",
    "macOS (Apple silicon)": "macos-aarch64", "macOS (Intel)": "macos-x86_64",
    "Windows x86-64": "windows-x86_64",
}
s = open(page).read()
for label, name in rows.items():
    f = next(k for k in sha if name in k)
    new = (f'<tr><td>{label}</td><td class="mono"><a class="link" href="/releases/{ver}/{f}">{f}</a></td>'
           f'<td class="mono muted">{sha[f]}</td></tr>')
    s, n = re.subn(r'<tr><td>' + re.escape(label) + r'</td>.*?</tr>', new, s)
    assert n == 1, label
open(page, "w").write(s)
EOF
fi
echo "done: $out"
