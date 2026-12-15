# assert
assert 1 + 1 == 2
try:
    assert 1 == 2
except AssertionError as e:
    print("plain", repr(e))
try:
    assert False, "with message"
except AssertionError as e:
    print("msg", e)
def check(v):
    assert isinstance(v, int), f"bad {v!r}"
    return v
print(check(3))
try:
    check("s")
except AssertionError as e:
    print(e)
try:
    assert [], ("tuple", 1)
except AssertionError as e:
    print(e.args)
