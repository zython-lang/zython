import getpass
from getpass import getuser, GetPassWarning

import os
os.environ["LOGNAME"] = "zyuser"
print(getuser())
print(GetPassWarning.__mro__[1].__name__, getpass.__all__)
