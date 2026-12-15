"""A directory synchronizer, the kind of system script people write: it
builds a source tree in a temporary folder, reads its rules from an INI
file with configparser, walks the tree, hashes files, mirrors changes to a
destination (copy, update, delete, ignore patterns), and reports.
"""
import configparser
import fnmatch
import hashlib
import os
import shutil
import stat
import tempfile
from pathlib import Path

CONFIG = """
[sync]
ignore = *.tmp, .cache/*, build/*
delete_extra = yes
chunk = 4096

[report]
show_unchanged = no
"""


def make_tree(root, files):
    for rel, content in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            p.write_bytes(content)
        else:
            p.write_text(content)


def digest(path, chunk):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while block := f.read(chunk):
            h.update(block)
    return h.hexdigest()


def ignored(rel, patterns):
    rel = rel.replace(os.sep, "/")
    return any(fnmatch.fnmatch(rel, p) for p in patterns)


def scan(root, patterns, chunk):
    entries = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(filenames):
            full = Path(dirpath) / name
            rel = full.relative_to(root).as_posix()
            if ignored(rel, patterns):
                continue
            entries[rel] = (full.stat().st_size, digest(full, chunk))
    return entries


def plan(src, dst, delete_extra):
    actions = []
    for rel, (size, h) in sorted(src.items()):
        if rel not in dst:
            actions.append(("copy", rel, size))
        elif dst[rel][1] != h:
            actions.append(("update", rel, size))
        else:
            actions.append(("same", rel, size))
    if delete_extra:
        for rel in sorted(set(dst) - set(src)):
            actions.append(("delete", rel, dst[rel][0]))
    return actions


def apply(actions, src_root, dst_root):
    done = {"copy": 0, "update": 0, "delete": 0, "same": 0}
    moved = 0
    for kind, rel, size in actions:
        done[kind] += 1
        target = dst_root / rel
        if kind in ("copy", "update"):
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src_root / rel, target)
            moved += size
        elif kind == "delete":
            target.unlink()
            parent = target.parent
            while parent != dst_root and not any(parent.iterdir()):
                parent.rmdir()
                parent = parent.parent
    return done, moved


def tree_lines(root):
    lines = []
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root)
        depth = len(rel.parts) - 1
        if path.is_dir():
            lines.append("  " * depth + rel.name + "/")
        else:
            lines.append("  " * depth + f"{rel.name} ({path.stat().st_size} B)")
    return lines


def main():
    cfg = configparser.ConfigParser()
    cfg.read_string(CONFIG)
    patterns = [p.strip() for p in cfg.get("sync", "ignore").split(",")]
    delete_extra = cfg.getboolean("sync", "delete_extra")
    chunk = cfg.getint("sync", "chunk")
    show_same = cfg.getboolean("report", "show_unchanged")
    print("rules:", patterns, delete_extra, chunk, show_same, "sections:", cfg.sections())

    base = Path(tempfile.mkdtemp(prefix="sync-"))
    src, dst = base / "src", base / "dst"
    make_tree(src, {
        "README.md": "# Project\n",
        "src/main.py": "print('hello')\n",
        "src/util/__init__.py": "",
        "src/util/strings.py": "def up(s):\n    return s.upper()\n",
        "data/blob.bin": bytes(range(256)) * 40,
        "notes.tmp": "scratch",
        ".cache/x": "cached",
        "build/out.o": b"\x7fELF",
    })
    make_tree(dst, {
        "README.md": "# Project\n",
        "src/main.py": "print('old')\n",
        "old/legacy.txt": "remove me",
        "old/deep/more.txt": "and me",
    })
    src_entries = scan(src, patterns, chunk)
    dst_entries = scan(dst, patterns, chunk)
    print("source files:", sorted(src_entries))
    actions = plan(src_entries, dst_entries, delete_extra)
    for kind, rel, size in actions:
        if kind != "same" or show_same:
            print(f"  {kind:<6} {rel} ({size} B)")
    done, moved = apply(actions, src, dst)
    print("applied:", done, "bytes moved:", moved)
    again = plan(scan(src, patterns, chunk), scan(dst, patterns, chunk), delete_extra)
    print("second pass changes:", [a for a in again if a[0] != "same"])
    print("\n".join(tree_lines(dst)))
    blob = dst / "data" / "blob.bin"
    os.chmod(blob, stat.S_IRUSR)
    mode = stat.filemode(os.stat(blob).st_mode)
    os.chmod(blob, stat.S_IRUSR | stat.S_IWUSR)
    print("mode:", mode, "same content:", digest(blob, 1000) == digest(src / "data" / "blob.bin", 7))
    print("suffixes:", sorted({p.suffix for p in dst.rglob("*") if p.is_file()}))
    print("stem/parent:", blob.stem, blob.parent.name, blob.with_suffix(".dat").name)
    total = sum(p.stat().st_size for p in dst.rglob("*") if p.is_file())
    print("total size:", total, "disk usage keys:", sorted(shutil.disk_usage(base)._fields))
    shutil.rmtree(base)
    print("cleaned up:", not base.exists())


if __name__ == "__main__":
    main()
