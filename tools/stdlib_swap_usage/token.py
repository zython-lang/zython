import token
from token import NAME, NUMBER, OP, STRING, ENDMARKER, tok_name, ISTERMINAL, ISNONTERMINAL, ISEOF, EXACT_TOKEN_TYPES

print(NAME, NUMBER, OP, STRING, ENDMARKER)
print(tok_name[NAME], tok_name[OP], tok_name[ENDMARKER])
print(ISTERMINAL(NAME), ISNONTERMINAL(NAME), ISEOF(ENDMARKER))
print(EXACT_TOKEN_TYPES["("], EXACT_TOKEN_TYPES["->"], EXACT_TOKEN_TYPES["**="], len(EXACT_TOKEN_TYPES) > 40)
print(sorted(token.__all__)[:3], token.LPAR, token.RPAR)
