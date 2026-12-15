import ntpath
for p in ("C:\\Users\\bob\\file.txt", "\\\\server\\share\\dir\\f.py", "relative\\path\\x", "C:/mixed/slash\\a", "", "C:", "\\root", "a\\..\\b\\.\\c"):
    print(repr(p), ntpath.split(p), ntpath.splitext(p), ntpath.splitdrive(p), ntpath.basename(p), ntpath.dirname(p))
    print("  ", ntpath.normpath(p), ntpath.isabs(p), ntpath.normcase(p))
print(ntpath.join("C:\\a", "b", "..\\c"), ntpath.join("C:\\a", "D:\\x"), ntpath.join("a", "\\b"), ntpath.join("", "x"))
print(ntpath.commonpath(["C:\\a\\b\\c", "C:\\a\\b\\d"]), ntpath.commonprefix(["C:\\ab", "C:\\ac"]))
print(ntpath.relpath("C:\\a\\b\\c", "C:\\a"), ntpath.splitroot("C:\\x\\y"), ntpath.sep, ntpath.altsep, ntpath.pathsep)
print(ntpath.isreserved("NUL"), ntpath.isreserved("a.txt"), ntpath.expandvars("$nothingsuchvar_xyz"))
