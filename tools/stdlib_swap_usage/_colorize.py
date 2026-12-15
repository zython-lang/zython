import _colorize
from _colorize import ANSIColors, NoColors, can_colorize, decolor, get_colors

print(repr(ANSIColors.RED), repr(ANSIColors.RESET), repr(NoColors.RED))
print(decolor(ANSIColors.RED + "x" + ANSIColors.RESET), isinstance(can_colorize(), bool))
c = get_colors(colorize=True)
print(repr(c.BOLD), repr(get_colors(colorize=False).BOLD))
