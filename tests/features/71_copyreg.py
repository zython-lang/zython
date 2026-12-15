# copyreg: dispatch_table, pickle(), extension registry errors.
import copyreg
print(callable(copyreg.pickle))
class P:
    def __init__(self, x):
        self.x = x
def red(p):
    return (P, (p.x,))
copyreg.pickle(P, red)
print(P in copyreg.dispatch_table)
copyreg.add_extension("m", "n", 240)
try:
    copyreg.add_extension("m", "o", 240)
except ValueError as e:
    print("VE", e)
copyreg.remove_extension("m", "n", 240)
try:
    copyreg.pickle(P, 5)
except TypeError as e:
    print("TE", e)
