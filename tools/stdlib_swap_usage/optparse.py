import optparse
from optparse import OptionParser, make_option, OptionValueError

p = OptionParser(usage="%prog [opts] files", version="1.0")
p.add_option("-v", "--verbose", action="store_true", dest="verbose", default=False)
p.add_option("-n", "--num", type="int", default=3, help="count")
p.add_option("-o", "--out", dest="out", metavar="FILE")
p.add_option("-t", action="append", dest="tags", default=[])
opts, args = p.parse_args(["-v", "-n", "7", "--out=x.txt", "-t", "a", "-t", "b", "f1", "f2"])
print(opts.verbose, opts.num, opts.out, opts.tags, args)
print(p.parse_args([])[0].num, p.get_usage().strip(), p.get_version())
print(p.format_option_help().splitlines()[0])
print(make_option("-q", action="store_true").dest)
print(sorted(o.get_opt_string() for o in p.option_list))
