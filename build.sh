#!/bin/sh
# Build Zython from source on Linux and macOS. Nothing needs to be installed
# first: the Zig toolchain Zython is written in (and compiles through) is
# downloaded the first time, checked against its SHA-256, into
# ~/.zython/zig — the same copy `zy` uses.
#
#     ./build.sh            build zy into zig-out/bin/zy
#     ./build.sh install    build and install into ~/.zython (bin/ and stdlib/),
#                           and put ~/.zython/bin on your PATH
#     ./build.sh test       run the compiler's unit tests
#     ./build.sh test-all   run every test suite (slow)
#     ./build.sh <step>     any other step of build.zig
#
# Variables: ZYTHON_HOME (instead of ~/.zython), ZY_ZIG (use this Zig binary).
set -eu

ZIG_VERSION="0.16.0"
ROOT="$(cd "$(dirname "$0")" && pwd)"
PREFIX="${ZYTHON_HOME:-$HOME/.zython}"

say() { printf '%s\n' "$*"; }
die() { printf 'build.sh: %s\n' "$*" >&2; exit 1; }

sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
    else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

find_zig() {
    if [ -n "${ZY_ZIG:-}" ]; then printf '%s' "$ZY_ZIG"; return; fi
    if [ -x "$PREFIX/zig/zig" ]; then printf '%s' "$PREFIX/zig/zig"; return; fi
    if command -v zig >/dev/null 2>&1 && [ "$(zig version 2>/dev/null)" = "$ZIG_VERSION" ]; then
        printf 'zig'; return
    fi
}

setup_zig() {
    command -v curl >/dev/null 2>&1 || die "curl is required"
    case "$(uname -s)" in Linux) os=linux ;; Darwin) os=macos ;; *) die "unsupported system: $(uname -s)" ;; esac
    case "$(uname -m)" in x86_64 | amd64) arch=x86_64 ;; aarch64 | arm64) arch=aarch64 ;; *) die "unsupported architecture: $(uname -m)" ;; esac
    key="$arch-$os"
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT INT TERM
    say "Setting up Zig $ZIG_VERSION ($key) in $PREFIX/zig (one time)..."
    curl -fsSL --retry 3 -o "$tmp/index.json" https://ziglang.org/download/index.json || die "could not read the Zig download index"
    field() {
        awk -v ver="\"$ZIG_VERSION\"" -v k="\"$key\"" -v f="\"$1\"" '
            index($0, ver ":") { inver = 1 }
            inver && index($0, k ":") { ink = 1 }
            inver && ink && index($0, f ":") { sub(/^[^:]*: *"/, ""); sub(/".*/, ""); print; exit }
        ' "$tmp/index.json"
    }
    url="$(field tarball)"
    want="$(field shasum)"
    [ -n "$url" ] && [ -n "$want" ] || die "Zig $ZIG_VERSION has no download for $key"
    curl -fL --retry 3 --progress-bar -o "$tmp/zig.tar.xz" "$url" || die "could not download $url"
    [ "$(sha256 "$tmp/zig.tar.xz")" = "$want" ] || die "SHA-256 mismatch for $url"
    rm -rf "$PREFIX/zig.partial" "$PREFIX/zig"
    mkdir -p "$PREFIX/zig.partial"
    tar -xJf "$tmp/zig.tar.xz" -C "$PREFIX/zig.partial" --strip-components=1
    mv "$PREFIX/zig.partial" "$PREFIX/zig"
}

ZIG="$(find_zig)"
if [ -z "$ZIG" ]; then
    setup_zig
    ZIG="$PREFIX/zig/zig"
fi

# The test suites call `zig` and `zy` by name: both go first on the PATH.
case "$ZIG" in */*) PATH="$(cd "$(dirname "$ZIG")" && pwd):$PATH" ;; esac
PATH="$ROOT/zig-out/bin:$PATH"
export PATH

cd "$ROOT"
step="${1:-}"
case "$step" in
    "")
        "$ZIG" build -Doptimize=ReleaseFast
        say "built: zig-out/bin/zy"
        ;;
    install)
        "$ZIG" build -Doptimize=ReleaseFast --prefix "$PREFIX"
        rm -rf "$PREFIX/stdlib"
        mkdir -p "$PREFIX/stdlib"
        (cd stdlib && tar --exclude=tests --exclude=zy-out --exclude=.zig-cache -cf - .) | (cd "$PREFIX/stdlib" && tar -xf -)
        line="export PATH=\"$PREFIX/bin:\$PATH\""
        case ":$PATH:" in
            *":$PREFIX/bin:"*) ;;
            *)
                case "$(basename "${SHELL:-}")" in
                    zsh) rc="$HOME/.zshrc" ;;
                    bash) if [ "$(uname -s)" = Darwin ]; then rc="$HOME/.bash_profile"; else rc="$HOME/.bashrc"; fi ;;
                    *) rc="$HOME/.profile" ;;
                esac
                if ! grep -qF "$PREFIX/bin" "$rc" 2>/dev/null; then
                    printf '\n# Zython\n%s\n' "$line" >> "$rc"
                    say "PATH updated in $rc (open a new terminal)."
                fi
                ;;
        esac
        say "installed: $PREFIX/bin/zy"
        ;;
    *)
        shift
        "$ZIG" build "$step" -Doptimize=ReleaseFast "$@"
        ;;
esac
