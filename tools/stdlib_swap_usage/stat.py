import os
import stat
from stat import S_ISDIR, S_ISREG, S_ISLNK, S_IMODE, S_IFMT, filemode

st = os.stat("/")
print(S_ISDIR(st.st_mode), S_ISREG(st.st_mode), S_ISLNK(st.st_mode))
print(filemode(0o100644), filemode(0o040755), filemode(0o120777), filemode(0o104755), filemode(0o101777))
print(oct(S_IMODE(0o100644)), oct(S_IFMT(0o100644)), stat.S_IRUSR, stat.S_IWGRP, stat.S_IXOTH, stat.S_ISUID)
print(stat.S_IFREG, stat.S_IFDIR, stat.ST_MODE, stat.ST_SIZE, stat.UF_HIDDEN)
