# abstract base classes
from abc import ABC, abstractmethod
class Shape(ABC):
    @abstractmethod
    def area(self): ...
    @property
    @abstractmethod
    def name(self): ...
    def show(self):
        return f"{self.name}: {self.area()}"
class Sq(Shape):
    def __init__(self, s): self.s = s
    def area(self): return self.s ** 2
    @property
    def name(self): return "sq"
class Bad(Shape):
    def area(self): return 0
print(Sq(3).show())
for cls in (Shape, Bad):
    try:
        cls()
    except TypeError:
        print("TypeError", cls.__name__)
print(isinstance(Sq(1), Shape), issubclass(Sq, Shape), Shape.__abstractmethods__ == {"area", "name"} or sorted(Shape.__abstractmethods__))
class Reg(ABC):
    pass
Reg.register(int)
print(isinstance(3, Reg), issubclass(str, Reg))
