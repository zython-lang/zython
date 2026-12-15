import grp

g = grp.getgrgid(0)
print(g.gr_name, g.gr_gid, type(g.gr_mem).__name__)
print(grp.getgrnam(g.gr_name).gr_gid)
try:
    grp.getgrnam("no-such-group-zy")
except KeyError:
    print("KeyError")
