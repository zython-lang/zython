from .. import core
from ..core import Thing
from . import helper
def run(x):
    return core.double(x) + helper.ONE, Thing(x).v
