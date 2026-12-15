"""shutil: copy, move and remove files and directory trees."""

import collections
import os


class Error(OSError):
    pass


class SameFileError(Error):
    pass


def copyfileobj(fsrc, fdst, length=65536):
    while True:
        buf = fsrc.read(length)
        if len(buf) == 0:
            return
        fdst.write(buf)


def copyfile(src, dst, follow_symlinks=True):
    """Copy the contents of `src` to `dst` (a file name). Returns `dst`."""
    if os.path.abspath(src) == os.path.abspath(dst):
        raise SameFileError(repr(src) + " and " + repr(dst) + " are the same file")
    fi = open(src, "rb")
    data = fi.read()
    fi.close()
    fo = open(dst, "wb")
    fo.write(data)
    fo.close()
    return dst


def copymode(src, dst, follow_symlinks=True):
    pass


def copystat(src, dst, follow_symlinks=True):
    pass


def copy(src, dst, follow_symlinks=True):
    """Copy `src` to `dst` (a file or a directory). Returns the new path."""
    if os.path.isdir(dst):
        dst = os.path.join(dst, os.path.basename(src))
    copyfile(src, dst)
    return dst


def copy2(src, dst, follow_symlinks=True):
    return copy(src, dst)


def copytree(src, dst, symlinks=False, ignore=None, copy_function=None, ignore_dangling_symlinks=False, dirs_exist_ok=False):
    """Copy the directory `src` and everything in it to `dst`."""
    # (What `src` holds is listed before `dst` is made: `dst` may be in it.)
    names = os.listdir(src)
    ignored = ignore(os.fspath(src), names) if ignore is not None else set()
    if os.path.exists(dst) and not dirs_exist_ok:
        raise FileExistsError("[Errno 17] File exists: " + repr(dst))
    os.makedirs(dst, exist_ok=True)
    for name in names:
        if name in ignored:
            continue
        s = os.path.join(src, name)
        d = os.path.join(dst, name)
        if os.path.isdir(s):
            copytree(s, d, symlinks, ignore, copy_function, ignore_dangling_symlinks, dirs_exist_ok)
        elif copy_function is not None:
            copy_function(s, d)
        else:
            copy2(s, d)
    return dst


def ignore_patterns(*patterns):
    """Function that can be used as copytree() ignore parameter.

    Patterns is a sequence of glob-style patterns
    that are used to exclude files"""
    import fnmatch

    def _ignore_patterns(path, names):
        ignored_names = []
        for pattern in patterns:
            ignored_names.extend(fnmatch.filter(names, pattern))
        return set(ignored_names)
    return _ignore_patterns


def rmtree(path, ignore_errors=False, onerror=None):
    """Remove the directory `path` and everything in it."""
    if not os.path.exists(path):
        if ignore_errors:
            return
        raise FileNotFoundError("[Errno 2] No such file or directory: " + repr(path))
    for name in os.listdir(path):
        p = os.path.join(path, name)
        if os.path.isdir(p) and not os.path.islink(p):
            rmtree(p, ignore_errors)
        else:
            os.remove(p)
    os.rmdir(path)


def move(src, dst, copy_function=None):
    """Move `src` to `dst` (into it, if `dst` is a directory)."""
    real = dst
    if os.path.isdir(dst):
        real = os.path.join(dst, os.path.basename(os.fspath(src).rstrip("/")))
        if os.path.exists(real):
            raise Error("Destination path '" + real + "' already exists")
    os.rename(src, real)
    return real


def which(cmd, mode=1, path=None):
    """The full path of the program `cmd` on the PATH, or None."""
    if "/" in cmd:
        if os.path.isfile(cmd):
            return cmd
        return None
    dirs = os.getenv("PATH", "")
    sep = ";" if os.name == "nt" else ":"
    exts = [""]
    if os.name == "nt":
        exts = ["", ".exe", ".bat", ".cmd"]
    for d in dirs.split(sep):
        if d == "":
            continue
        for e in exts:
            p = os.path.join(d, cmd + e)
            if os.path.isfile(p):
                return p
    return None


class _Usage:
    def __init__(self, total, used, free):
        self.total = total
        self.used = used
        self.free = free


class terminal_size:
    """The size of a terminal: `columns` and `lines`, also as a pair."""

    def __init__(self, columns, lines):
        self.columns = columns
        self.lines = lines

    def __getitem__(self, i):
        if i == 0 or i == -2:
            return self.columns
        if i == 1 or i == -1:
            return self.lines
        raise IndexError("tuple index out of range")

    def __len__(self):
        return 2

    def __iter__(self):
        return iter([self.columns, self.lines])

    def __eq__(self, other):
        return self.columns == other[0] and self.lines == other[1]

    def __repr__(self):
        return "os.terminal_size(columns=" + str(self.columns) + ", lines=" + str(self.lines) + ")"


def get_terminal_size(fallback=(80, 24)):
    """`COLUMNS` and `LINES` when set, else the terminal on standard output,
    else `fallback`."""
    cols = os.getenv("COLUMNS", "")
    lines = os.getenv("LINES", "")
    c = int(cols) if cols.isdigit() else 0
    ln = int(lines) if lines.isdigit() else 0
    if c <= 0 or ln <= 0:
        tc, tl = os._term_size()
        if c <= 0:
            c = tc if tc > 0 else fallback[0]
        if ln <= 0:
            ln = tl if tl > 0 else fallback[1]
    return terminal_size(c, ln)


# As CPython's: a named tuple (`_fields`, `_asdict`, its repr).
_ntuple_diskusage = collections.namedtuple("usage", "total used free")


def disk_usage(path):
    """Return disk usage statistics about the given path.

    Returned value is a named tuple with attributes 'total', 'used' and
    'free', which are the amount of total, used and free space, in bytes.
    """
    st = os.statvfs(path)
    free = st.f_bavail * st.f_frsize
    total = st.f_blocks * st.f_frsize
    used = (st.f_blocks - st.f_bfree) * st.f_frsize
    return _ntuple_diskusage(total, used, free)
