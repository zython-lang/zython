"""grp: the group database (/etc/group).

`getgrnam(name)`, `getgrgid(gid)` and `getgrall()` return `struct_group`
entries with the fields `gr_name`, `gr_passwd`, `gr_gid` and `gr_mem` (also
reachable by index).
"""

__all__ = ["struct_group", "getgrgid", "getgrnam", "getgrall"]


class struct_group:
    # One entry of the group database: a 4-item sequence with named fields.

    def __init__(self, gr_name, gr_passwd, gr_gid, gr_mem):
        self.gr_name = gr_name
        self.gr_passwd = gr_passwd
        self.gr_gid = gr_gid
        self.gr_mem = gr_mem

    def _fields(self):
        return [self.gr_name, self.gr_passwd, self.gr_gid, self.gr_mem]

    def __getitem__(self, i):
        return self._fields()[i]

    def __len__(self):
        return 4

    def __iter__(self):
        return iter(self._fields())

    def __eq__(self, other):
        return isinstance(other, struct_group) and self._fields() == other._fields()

    def __repr__(self):
        return ("grp.struct_group(gr_name=%r, gr_passwd=%r, gr_gid=%d, gr_mem=%r)"
                % (self.gr_name, self.gr_passwd, self.gr_gid, self.gr_mem))


def getgrall():
    """Return a list of all available group database entries."""
    entries = []
    try:
        with open("/etc/group") as f:
            text = f.read()
    except OSError:
        return entries
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split(":")
        if len(parts) != 4:
            continue
        try:
            gid = int(parts[2])
        except ValueError:
            continue
        members = [m for m in parts[3].split(",") if m]
        entries.append(struct_group(parts[0], parts[1], gid, members))
    return entries


def getgrgid(id):
    """Return the group database entry for the given numeric group ID."""
    for e in getgrall():
        if e.gr_gid == id:
            return e
    raise KeyError("getgrgid(): gid not found: %d" % id)


def getgrnam(name):
    """Return the group database entry for the given group name."""
    for e in getgrall():
        if e.gr_name == name:
            return e
    raise KeyError("getgrnam(): name not found: %r" % name)
