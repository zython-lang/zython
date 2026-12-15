import pwd

p = pwd.getpwuid(0)
print(p.pw_name, p.pw_uid, p.pw_gid, p.pw_dir)
print(pwd.getpwnam("root").pw_uid, len(p))
try:
    pwd.getpwnam("no-such-user-zy")
except KeyError:
    print("KeyError")
