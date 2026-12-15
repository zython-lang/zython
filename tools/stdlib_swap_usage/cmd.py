import cmd
import io
from cmd import Cmd

class Shell(Cmd):
    prompt = "(zy) "
    intro = "hello"
    def do_greet(self, arg):
        """Greet someone."""
        self.stdout.write("hi %s\n" % arg)
    def do_quit(self, arg):
        return True
    def default(self, line):
        self.stdout.write("unknown: %s\n" % line)
    def emptyline(self):
        pass

out = io.StringIO()
sh = Shell(stdin=io.StringIO("greet bob\nnope x\n\nhelp greet\nquit\n"), stdout=out)
sh.use_rawinput = False
sh.cmdloop()
print(out.getvalue(), end="")
print(sh.parseline("greet  a b"), sh.get_names().count("do_greet"), Cmd.identchars[:3])
print(sh.completenames("gr"))
