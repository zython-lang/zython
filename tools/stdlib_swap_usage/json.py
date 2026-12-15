import json

s = json.dumps({"b": [1, 2.5, None, True], "a": "é\n"}, sort_keys=True)
print(s)
print(json.dumps({"a": 1, "b": [1, 2]}, indent=2), json.dumps([1, 2], separators=(",", ":")))
print(json.loads('{"x": [1, 2, {"y": null}], "z": 1.5e2, "w": "\\u00e9"}'))
print(json.dumps("é", ensure_ascii=False), json.dumps("é"))
try:
    json.loads("{bad")
except json.JSONDecodeError as ex:
    print("JSONDecodeError", ex.pos)
print(json.loads("[1, 2]", parse_int=str), json.dumps({1: "a"}))
