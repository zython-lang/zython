"""platform: the system the program runs on."""

import os
import sys


def system():
    """'Linux', 'Darwin' or 'Windows'."""
    p = sys.platform
    if p.startswith("linux"):
        return "Linux"
    if p == "darwin":
        return "Darwin"
    if p == "win32":
        return "Windows"
    if p.startswith("freebsd"):
        return "FreeBSD"
    return ""


def _uname(flag):
    if os.name == "nt":
        return ""
    import subprocess
    return subprocess.getoutput("uname " + flag).strip()


def machine():
    """The processor architecture ('x86_64', 'arm64', 'AMD64'...)."""
    if os.name == "nt":
        return os.getenv("PROCESSOR_ARCHITECTURE", "")
    return _uname("-m")


def node():
    """The computer's network name."""
    if os.name == "nt":
        return os.getenv("COMPUTERNAME", "")
    return _uname("-n")


def release():
    if os.name == "nt":
        return ""
    return _uname("-r")


def version():
    if os.name == "nt":
        return ""
    return _uname("-v")


def processor():
    if os.name == "nt":
        return os.getenv("PROCESSOR_IDENTIFIER", "")
    p = _uname("-p")
    if p == "unknown":
        return ""
    return p


def python_version():
    """The Python version Zython implements, as 'major.minor.micro'."""
    v = sys.version_info
    return str(v[0]) + "." + str(v[1]) + "." + str(v[2])


def python_version_tuple():
    v = sys.version_info
    return (str(v[0]), str(v[1]), str(v[2]))


def python_implementation():
    return "Zython"


def platform(aliased=False, terse=False):
    s = system()
    if terse:
        return s
    return s + "-" + release() + "-" + machine()


def architecture():
    return ("64bit", "")


class _Uname:
    def __init__(self):
        self.system = system()
        self.node = node()
        self.release = release()
        self.version = version()
        self.machine = machine()

    def __repr__(self):
        return "uname_result(system=" + repr(self.system) + ", node=" + repr(self.node) + ", release=" + repr(self.release) + ", version=" + repr(self.version) + ", machine=" + repr(self.machine) + ")"


def uname():
    return _Uname()
