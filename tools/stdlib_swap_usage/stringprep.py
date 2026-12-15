import stringprep
from stringprep import in_table_a1, in_table_b1, map_table_b2, in_table_c11, in_table_c12, in_table_d1, in_table_d2, map_table_b3

print(in_table_a1("ȡ"), in_table_a1("a"), in_table_b1("­"), in_table_b1("a"))
print(map_table_b2("A"), map_table_b2("ß"), map_table_b3("A"))
print(in_table_c11(" "), in_table_c11("a"), in_table_c12(" "), in_table_d1("א"), in_table_d2("a"))
print(stringprep.in_table_c21("\x01"), stringprep.in_table_c3(""), stringprep.in_table_c8("̀"))
