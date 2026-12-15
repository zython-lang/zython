import copyreg
from copyreg import pickle, dispatch_table, constructor, add_extension, remove_extension

class Pt:
    def __init__(self, x, y):
        self.x = x
        self.y = y
def reduce_pt(p):
    return Pt, (p.x, p.y)
pickle(Pt, reduce_pt)
print(dispatch_table[Pt] is reduce_pt, Pt in dispatch_table)
add_extension("zymod", "zyname", 240)
print(copyreg._extension_registry[("zymod", "zyname")], copyreg._inverted_registry[240])
remove_extension("zymod", "zyname", 240)
print(("zymod", "zyname") in copyreg._extension_registry)
print(copyreg._reconstructor.__name__, copyreg.__all__)
