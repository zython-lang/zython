import abc
t = abc.get_cache_token()
print(type(t).__name__, t == abc.get_cache_token())
class A(abc.ABC):
    pass
print(abc.get_cache_token() == t, hasattr(abc, "abstractmethod"))
