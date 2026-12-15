import io
import curses

buf = io.StringIO()
scr = curses.initscr(stream=buf, lines=10, cols=30)
curses.start_color()
curses.init_pair(1, curses.COLOR_GREEN, curses.COLOR_BLACK)
curses.noecho()
curses.cbreak()
curses.curs_set(0)

scr.box()
scr.addstr(1, 2, "Zython Curses", curses.A_BOLD | curses.color_pair(1))
scr.addstr(2, 2, "Row 2")
scr.refresh()

sub = scr.derwin(4, 16, 4, 2)
sub.box()
sub.addstr(1, 2, "SubWin")
sub.refresh()

curses.ungetch("q")
ch = scr.getch()
key_ok = (ch == ord("q"))

lines = scr.render_lines()
sub_lines = sub.render_lines()

curses.endwin()
ansi = buf.getvalue()

print("maxyx:", scr.getmaxyx())
print("has_colors:", curses.has_colors(), "pair1:", curses.pair_content(1))
print("title_row:", "Zython Curses" in lines[1], "row2:", "Row 2" in lines[2])
print("box_corners:", lines[0][0] == curses.ACS_ULCORNER and lines[0][29] == curses.ACS_URCORNER)
print("sub_text:", "SubWin" in sub_lines[1])
print("ansi_alt:", "\x1b[?1049h" in ansi and "\x1b[?1049l" in ansi)
print("ansi_sgr:", "\x1b[0;1;32;40m" in ansi)
print("key_ok:", key_ok, "ended:", curses.isendwin())
