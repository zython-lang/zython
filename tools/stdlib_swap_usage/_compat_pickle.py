import _compat_pickle
from _compat_pickle import NAME_MAPPING, IMPORT_MAPPING, REVERSE_NAME_MAPPING, REVERSE_IMPORT_MAPPING

print(IMPORT_MAPPING["__builtin__"], NAME_MAPPING[("__builtin__", "xrange")], REVERSE_IMPORT_MAPPING["builtins"], REVERSE_NAME_MAPPING[("builtins", "range")])
print(len(IMPORT_MAPPING) > 20, len(NAME_MAPPING) > 40, _compat_pickle.PYTHON2_EXCEPTIONS[:2])
