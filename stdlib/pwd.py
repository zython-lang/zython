"""pwd: the password database (/etc/passwd).

`getpwnam(name)`, `getpwuid(uid)` and `getpwall()` return `struct_passwd`
entries with the fields `pw_name`, `pw_passwd`, `pw_uid`, `pw_gid`,
`pw_gecos`, `pw_dir` and `pw_shell` (also reachable by index).
"""

__all__ = ["struct_passwd", "getpwuid", "getpwnam", "getpwall"]


class struct_passwd:
    # One entry of the password database: a 7-item sequence with named fields.

    def __init__(self, pw_name, pw_passwd, pw_uid, pw_gid, pw_gecos, pw_dir,
                 pw_shell):
        self.pw_name = pw_name
        self.pw_passwd = pw_passwd
        self.pw_uid = pw_uid
        self.pw_gid = pw_gid
        self.pw_gecos = pw_gecos
        self.pw_dir = pw_dir
        self.pw_shell = pw_shell

    def _fields(self):
        return [self.pw_name, self.pw_passwd, self.pw_uid, self.pw_gid,
                self.pw_gecos, self.pw_dir, self.pw_shell]

    def __getitem__(self, i):
        return self._fields()[i]

    def __len__(self):
        return 7

    def __iter__(self):
        return iter(self._fields())

    def __eq__(self, other):
        return isinstance(other, struct_passwd) and self._fields() == other._fields()

    def __hash__(self):
        return hash(tuple(self._fields()))

    def __repr__(self):
        return ("pwd.struct_passwd(pw_name=%r, pw_passwd=%r, pw_uid=%d, "
                "pw_gid=%d, pw_gecos=%r, pw_dir=%r, pw_shell=%r)"
                % (self.pw_name, self.pw_passwd, self.pw_uid, self.pw_gid,
                   self.pw_gecos, self.pw_dir, self.pw_shell))


def getpwall():
    """Return a list of all available password database entries."""
    entries = []
    try:
        with open("/etc/passwd") as f:
            text = f.read()
    except OSError:
        return entries
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split(":")
        if len(parts) != 7:
            continue
        try:
            uid = int(parts[2])
            gid = int(parts[3])
        except ValueError:
            continue
        entries.append(struct_passwd(parts[0], parts[1], uid, gid,
                                     parts[4], parts[5], parts[6]))
    return entries


def getpwuid(uid):
    """Return the password database entry for the given numeric user ID."""
    for e in getpwall():
        if e.pw_uid == uid:
            return e
    raise KeyError("getpwuid(): uid not found: %d" % uid)


def getpwnam(name):
    """Return the password database entry for the given user name."""
    for e in getpwall():
        if e.pw_name == name:
            return e
    raise KeyError("getpwnam(): name not found: %r" % name)
