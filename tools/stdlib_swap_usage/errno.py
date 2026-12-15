import errno
import os

print(errno.ENOENT, errno.EACCES, errno.EEXIST, errno.EINVAL)
print(errno.errorcode[errno.ENOENT], os.strerror(errno.ENOENT))
print(errno.EAGAIN == errno.EWOULDBLOCK, sorted(errno.errorcode)[:3])
