"""pathlib: filesystem paths as objects (`Path("a") / "b.txt"`)."""

import os
import fnmatch
import glob as _glob


def _norm(s):
    """Collapse `//` and `/./`, drop a trailing `/` (as PurePath does)."""
    if s == "":
        return "."
    absolute = s.startswith("/")
    parts = []
    for p in s.split("/"):
        if p == "" or p == ".":
            continue
        parts.append(p)
    body = "/".join(parts)
    if absolute:
        return "/" + body
    if body == "":
        return "."
    return body


class PurePath:
    """A path, without touching the filesystem."""

    def __init__(self, *args):
        s = ""
        for a in args:
            t = str(a)
            if t.startswith("/") or s == "":
                s = t
            elif t != "":
                s = s + "/" + t
        self._s = _norm(s)

    def __str__(self):
        return self._s

    def __fspath__(self):
        return self._s

    def __repr__(self):
        return "PurePosixPath(" + repr(self._s) + ")"

    def __eq__(self, other):
        return self._s == str(other)

    def __hash__(self):
        return hash(self._s)

    def __lt__(self, other):
        return self._s < str(other)

    def __truediv__(self, other):
        return PurePath(self._s, str(other))

    def __rtruediv__(self, other):
        return PurePath(str(other), self._s)

    @property
    def parts(self):
        out = []
        if self._s == ".":
            return tuple(out)
        if self._s.startswith("/"):
            out.append("/")
        for p in self._s.split("/"):
            if p != "":
                out.append(p)
        return tuple(out)

    @property
    def name(self):
        if self._s == "." or self._s == "/":
            return ""
        return self._s[self._s.rfind("/") + 1:]

    @property
    def suffix(self):
        nm = self.name
        i = nm.rfind(".")
        if i <= 0 or i == len(nm) - 1:
            return ""
        return nm[i:]

    @property
    def suffixes(self):
        nm = self.name
        if nm.endswith("."):
            return []
        nm = nm.lstrip(".")
        out = []
        for p in nm.split(".")[1:]:
            out.append("." + p)
        return out

    @property
    def stem(self):
        nm = self.name
        sx = self.suffix
        if sx == "":
            return nm
        return nm[:len(nm) - len(sx)]

    @property
    def anchor(self):
        return "/" if self._s.startswith("/") else ""

    @property
    def root(self):
        return self.anchor

    @property
    def drive(self):
        return ""

    def _parent_str(self):
        s = self._s
        if s == "/" or s == ".":
            return s
        i = s.rfind("/")
        if i < 0:
            return "."
        if i == 0:
            return "/"
        return s[:i]

    @property
    def parent(self):
        return PurePath(self._parent_str())

    def is_absolute(self):
        return self._s.startswith("/")

    def as_posix(self):
        return self._s

    def joinpath(self, *others):
        s = self._s
        for o in others:
            s = PurePath(s, str(o))._s
        return PurePath(s)

    def with_name(self, name):
        if self.name == "":
            raise ValueError(repr(self) + " has an empty name")
        return PurePath(self._parent_str(), name)

    def with_stem(self, stem):
        return self.with_name(stem + self.suffix)

    def with_suffix(self, suffix):
        if suffix != "" and not suffix.startswith("."):
            raise ValueError("Invalid suffix " + repr(suffix))
        return self.with_name(self.stem + suffix)

    def relative_to(self, other):
        o = str(PurePath(str(other)))
        s = self._s
        if o == ".":
            return PurePath(s)
        if s == o:
            return PurePath(".")
        prefix = o if o.endswith("/") else o + "/"
        if not s.startswith(prefix):
            raise ValueError(repr(s) + " is not in the subpath of " + repr(o))
        return PurePath(s[len(prefix):])

    def is_relative_to(self, other):
        o = str(PurePath(str(other)))
        prefix = o if o.endswith("/") else o + "/"
        return self._s == o or self._s.startswith(prefix) or o == "."

    def match(self, pattern):
        pat_parts = [str(p) for p in str(pattern).split("/") if p != ""]
        mine = list(self.parts)
        if pattern.startswith("/"):
            if len(pat_parts) + 1 != len(mine):
                return False
            mine = mine[1:]
        if len(pat_parts) > len(mine):
            return False
        tail = mine[len(mine) - len(pat_parts):]
        for k in range(len(pat_parts)):
            if not fnmatch.fnmatchcase(tail[k], pat_parts[k]):
                return False
        return True


class _Stat:
    def __init__(self, size, mtime):
        self.st_size = size
        self.st_mtime = mtime


class Path(PurePath):
    """A path on the local filesystem."""

    def __repr__(self):
        return "PosixPath(" + repr(self._s) + ")"

    def __truediv__(self, other):
        return Path(self._s, str(other))

    def __rtruediv__(self, other):
        return Path(str(other), self._s)

    @property
    def parent(self):
        return Path(self._parent_str())

    @property
    def parents(self):
        out = []
        p = self._s
        while True:
            q = Path(p)._parent_str()
            if q == p:
                break
            out.append(Path(q))
            p = q
        return out

    def joinpath(self, *others):
        s = self._s
        for o in others:
            s = PurePath(s, str(o))._s
        return Path(s)

    def with_name(self, name):
        if self.name == "":
            raise ValueError(repr(self) + " has an empty name")
        return Path(self._parent_str(), name)

    def with_stem(self, stem):
        return self.with_name(stem + self.suffix)

    def with_suffix(self, suffix):
        if suffix != "" and not suffix.startswith("."):
            raise ValueError("Invalid suffix " + repr(suffix))
        return self.with_name(self.stem + suffix)

    def relative_to(self, other):
        return Path(str(PurePath.relative_to(self, other)))

    @staticmethod
    def cwd():
        return Path(os.getcwd())

    @staticmethod
    def home():
        return Path(os.path.expanduser("~"))

    def absolute(self):
        if self.is_absolute():
            return Path(self._s)
        return Path(os.getcwd(), self._s)

    def resolve(self, strict=False):
        return Path(os.path.normpath(os.path.abspath(self._s)))

    def expanduser(self):
        return Path(os.path.expanduser(self._s))

    def exists(self):
        return os.path.exists(self._s)

    def is_file(self):
        return os.path.isfile(self._s)

    def is_dir(self):
        return os.path.isdir(self._s)

    def is_symlink(self):
        return os.path.islink(self._s)

    def stat(self):
        return _Stat(os.path.getsize(self._s), os.path.getmtime(self._s))

    def iterdir(self):
        out = []
        for nm in sorted(os.listdir(self._s)):
            out.append(Path(self._s, nm))
        return iter(out)

    def glob(self, pattern):
        base = "" if self._s == "." else self._s
        prefix = "" if base == "" else base + "/"
        out = []
        for p in _glob.glob(prefix + pattern, recursive=("**" in pattern)):
            out.append(Path(p))
        return iter(out)

    def rglob(self, pattern):
        return self.glob("**/" + pattern)

    def mkdir(self, mode=0o777, parents=False, exist_ok=False):
        if parents:
            if self.is_dir():
                if not exist_ok:
                    raise FileExistsError("[Errno 17] File exists: " + repr(self._s))
                return
            os.makedirs(self._s, mode, exist_ok=exist_ok)
        else:
            if exist_ok and self.is_dir():
                return
            os.mkdir(self._s, mode)

    def rmdir(self):
        os.rmdir(self._s)

    def unlink(self, missing_ok=False):
        if missing_ok and not os.path.exists(self._s):
            return
        os.remove(self._s)

    def rename(self, target):
        os.rename(self._s, str(target))
        return Path(str(target))

    def replace(self, target):
        os.replace(self._s, str(target))
        return Path(str(target))

    def touch(self, exist_ok=True):
        if os.path.exists(self._s):
            if not exist_ok:
                raise FileExistsError("[Errno 17] File exists: " + repr(self._s))
            return
        f = open(self._s, "a")
        f.close()

    def read_text(self, encoding="utf-8"):
        f = open(self._s, "r")
        data = f.read()
        f.close()
        return data

    def write_text(self, data, encoding="utf-8"):
        f = open(self._s, "w")
        f.write(data)
        f.close()
        return len(data)

    def read_bytes(self):
        f = open(self._s, "rb")
        data = f.read()
        f.close()
        return data

    def write_bytes(self, data):
        f = open(self._s, "wb")
        f.write(data)
        f.close()
        return len(data)

    def open(self, mode="r"):
        return open(self._s, mode)


PosixPath = Path
PurePosixPath = PurePath
