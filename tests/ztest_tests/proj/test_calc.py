from calc import add
def test_add():
    assert add(2, 3) == 5
def test_fail():
    assert add(2, 2) == 5, "bad sum"
def test_raise():
    {}["x"]
def helper(x):
    return x
