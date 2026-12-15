import platform

print(platform.system(), type(platform.machine()).__name__)
print(isinstance(platform.python_version(), str), platform.python_implementation())
print(len(platform.python_version_tuple()), isinstance(platform.node(), str))
