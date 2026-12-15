import opcode

print(opcode.opmap["LOAD_CONST"], opcode.opmap["RETURN_VALUE"], opcode.HAVE_ARGUMENT)
print(opcode.opname[opcode.opmap["BINARY_OP"]], len(opcode.opname) >= 256)
print(opcode.hasarg == sorted(opcode.hasarg), len(opcode.hasconst), len(opcode.hasname) > 5, len(opcode.hasjump) > 5)
print(opcode.stack_effect(opcode.opmap["LOAD_CONST"], 0), opcode.stack_effect(opcode.opmap["BUILD_LIST"], 3))
print(opcode.stack_effect(opcode.opmap["POP_TOP"]), opcode.stack_effect(opcode.opmap["CALL"], 2))
print(opcode.cmp_op, opcode.hascompare, opcode.hasfree)
print(opcode.opmap["NOP"], opcode.opmap["RESUME"], opcode.MIN_INSTRUMENTED_OPCODE)
print(opcode._specializations["BINARY_OP"][:2], opcode._specialized_opmap["BINARY_OP_ADD_INT"] > 0)
print(opcode._nb_ops[0], len(opcode._nb_ops))
