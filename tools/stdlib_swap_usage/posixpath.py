import posixpath
from posixpath import join, split, splitext, basename, dirname, normpath, abspath, relpath, commonpath, isabs, expanduser

print(join("/a", "b", "../c"), join("a", "/b"), join("a/", "b"), join("", "x"))
print(split("/a/b/c.txt"), split("c"), split("/"), splitext("a/b.tar.gz"), splitext(".bashrc"))
print(basename("/x/y/"), dirname("/x/y/z"), dirname("z"))
print(normpath("/a/./b//../c/"), normpath(""), normpath("//a"), normpath("../.."))
print(relpath("/a/b/c", "/a"), relpath("/a", "/a/b"), commonpath(["/a/b", "/a/c"]))
print(isabs("/x"), isabs("x"), posixpath.sep, posixpath.pathsep, posixpath.curdir)
print(posixpath.expandvars("$ZY_NOPE_X/y"), expanduser("~nosuchuserzy"), posixpath.normcase("A/B"))
print(posixpath.splitroot("//x/y"), posixpath.splitdrive("/a/b"), posixpath.ismount("/no/such"))
