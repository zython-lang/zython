# own modules and packages, relative imports
import featpkg
from featpkg import double, core
from featpkg.sub import leaf
from featpkg.sub.helper import ONE as one
import featpkg.sub.leaf as lf
print(featpkg.VERSION, double(4), core.double(5), core.Thing(3).v)
print(leaf.run(10), one, lf is leaf)
print(featpkg.__name__, leaf.__name__, core.__name__)
print(hasattr(featpkg, "core"), hasattr(featpkg.sub, "helper"))
try:
    import featpkg.missing
except ImportError:
    print("ImportError")

# A module imported where an `except ImportError` would leave None is true
# (`if mod:`, `not mod`, a base chosen by it: xmlrpc's GzipDecodedResponse).
try:
    import textwrap as maybe_mod
except ImportError:
    maybe_mod = None

class Wrapper(maybe_mod.TextWrapper if maybe_mod else object):
    pass

print(bool(maybe_mod) if maybe_mod else "none", not maybe_mod, Wrapper(width=5).wrap("aa bb cc"))
