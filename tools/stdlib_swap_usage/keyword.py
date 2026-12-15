import keyword
from keyword import iskeyword, issoftkeyword, kwlist, softkwlist

print(iskeyword("class"), iskeyword("print"), iskeyword("None"), iskeyword("match"))
print(issoftkeyword("match"), issoftkeyword("_"), issoftkeyword("class"))
print(len(kwlist) > 30, sorted(kwlist)[:4], "async" in kwlist)
print(sorted(softkwlist))
