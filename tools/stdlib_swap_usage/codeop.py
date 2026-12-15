import codeop
print(codeop.compile_command("x = 1") is not None)
print(codeop.compile_command("if True:") is None)
print(codeop.compile_command("for i in range(2):\n    pass\n") is not None)
try:
    codeop.compile_command("1 +* 2")
except SyntaxError as e:
    print("SyntaxError")
print(type(codeop.CommandCompiler()).__name__, type(codeop.Compile()).__name__)
