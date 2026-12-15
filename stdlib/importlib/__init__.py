"""importlib: every module a program uses is compiled into it; `import_module`
imports one by its name, as `__import__` does (running its code the first
time), from the modules the program links: those it imports, and those the
names of its dynamic imports say (`"pkg." + x`: every module of `pkg`)."""


import sys


def _resolve_name(name, package, level):
    """Resolve a relative module name to an absolute one."""
    bits = package.rsplit('.', level - 1)
    if len(bits) < level:
        raise ImportError('attempted relative import beyond top-level package')
    base = bits[0]
    return f'{base}.{name}' if name else base


def import_module(name, package=None):
    """Import a module.

    The 'package' argument is required when performing a relative import. It
    specifies the package to use as the anchor point from which to resolve the
    relative import to an absolute import.

    """
    level = 0
    if name.startswith('.'):
        if not package:
            raise TypeError("the 'package' argument is required to perform a "
                            f"relative import for {name!r}")
        for character in name:
            if character != '.':
                break
            level += 1
    if not isinstance(name, str):
        raise TypeError(f'module name must be str, not {type(name)}')
    name = name[level:]
    if level > 0:
        name = _resolve_name(name, package, level)
    elif not name:
        raise ValueError('Empty module name')
    return __zy_import_dyn(name, ["*"])


def invalidate_caches():
    pass


def reload(module):
    """Re-execute a previously imported module's top-level code and return it."""
    if type(module).__name__ != "module":
        raise TypeError("reload() argument must be a module")
    name = getattr(module, "__name__", None)
    if isinstance(name, str):
        sys.__zy_reload_module(name)
    return module
