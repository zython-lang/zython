#!/bin/sh
# zig_cache_prune.sh <cache-dir> [keep]
# Zig never removes old outputs from a local cache: each Debug build of zy
# leaves a ~236 MB binary in <cache-dir>/o/<hash>/zy, and nothing points to
# the older ones again. Keeps the newest <keep> (default 3) of those
# directories and removes the rest; everything else in the cache stays.
cache=${1:?usage: zig_cache_prune.sh <cache-dir> [keep]}
keep=${2:-3}
[ -d "$cache/o" ] || exit 0
ls -t "$cache"/o/*/zy 2>/dev/null | tail -n +"$((keep + 1))" | while IFS= read -r f; do
    d=$(dirname -- "$f")
    case "$d" in
        "$cache"/o/?*) rm -rf -- "$d" ;;
    esac
done
exit 0
