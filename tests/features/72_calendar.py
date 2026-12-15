# calendar: IntEnum days and months, month text, ranges, class-body calls.
import calendar
print(calendar.isleap(2024), calendar.isleap(1900), calendar.leapdays(2000, 2025))
print(calendar.monthrange(2024, 2), calendar.weekday(2024, 1, 1), calendar.MONDAY, calendar.FEBRUARY)
print(calendar.month(2024, 1))
print(calendar.month_name[1], calendar.month_abbr[12], calendar.day_name[0], calendar.day_abbr[6], len(calendar.month_name))
print(list(calendar.Calendar().iterweekdays()), calendar.Calendar(6).getfirstweekday())
print(calendar.monthcalendar(2024, 2)[0])
c = calendar.TextCalendar(calendar.SUNDAY)
print(c.formatmonth(2023, 12))
print(calendar.Day.MONDAY + 1, calendar.Month.MARCH * 2, int(calendar.Day.FRIDAY), calendar.Day(3))
