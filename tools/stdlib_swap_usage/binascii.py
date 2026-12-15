import binascii

print(binascii.hexlify(b"\x00\xffab"), binascii.unhexlify("00ff6162"))
print(binascii.b2a_base64(b"hello world"), binascii.a2b_base64(b"aGVsbG8="))
print(binascii.crc32(b"hello"), binascii.crc32(b"world", 5))
print(binascii.b2a_hex(b"\x01\x02", b"-"))
try:
    binascii.unhexlify("zz")
except binascii.Error as ex:
    print("Error")
