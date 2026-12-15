import _opcode

FLAGS = (_opcode.has_arg, _opcode.has_const, _opcode.has_name, _opcode.has_jump,
         _opcode.has_free, _opcode.has_local, _opcode.has_exc, _opcode.is_valid)
for f in FLAGS:
    print(sum(1 for op in range(-3, 600) if f(op)), [op for op in range(0, 600) if f(op)][:12])


def effect(op, oparg, jump):
    try:
        return _opcode.stack_effect(op, oparg, jump=jump)
    except ValueError as e:
        return str(e)


total = 0
errors = 0
for op in range(-2, 600):
    for jump in (None, False, True):
        for oparg in (None, 0, 1, 2, 3, 7, 100, 255, 256, 257, 4095, 65535):
            r = effect(op, oparg, jump)
            if isinstance(r, str):
                errors += 1
            else:
                total += r * (op + 1) + oparg * 3 if oparg is not None else r * (op + 1)
print(total, errors)
print(effect(31, None, None), effect(82, 5, True), effect(118, 258, None), effect(80, 3, False), effect(999, None, None))
try:
    _opcode.stack_effect(31, jump=1)
except ValueError as e:
    print(e)
try:
    _opcode.has_arg("a")
except TypeError as e:
    print(e)
try:
    _opcode.has_arg(2 ** 40)
except OverflowError as e:
    print(e)
print(_opcode.get_intrinsic1_descs())
print(_opcode.get_intrinsic2_descs())
print(_opcode.get_nb_ops()[:6], len(_opcode.get_nb_ops()))
print(_opcode.get_special_method_names())
print(_opcode.get_specialization_stats())
try:
    _opcode.get_executor(compile("1", "a", "eval"), 0)
except RuntimeError as e:
    print(e)
