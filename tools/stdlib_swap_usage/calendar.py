import calendar
from calendar import monthrange, isleap, leapdays, weekday, month_name, day_name, monthcalendar, TextCalendar, Calendar, timegm

print(monthrange(2024, 2), monthrange(2023, 2), isleap(1900), isleap(2000), leapdays(2000, 2025))
print(weekday(2024, 3, 15), month_name[3], day_name[0], calendar.month_abbr[12], calendar.day_abbr[6])
print(monthcalendar(2024, 2)[0], len(monthcalendar(2024, 2)))
print(TextCalendar(firstweekday=6).formatmonth(2024, 2))
print(list(Calendar().itermonthdays(2024, 2))[:6], list(Calendar().iterweekdays())[:3])
print(timegm((2000, 1, 1, 0, 0, 0)), calendar.IllegalMonthError.__name__)
print(calendar.weekheader(2), calendar.firstweekday())
try:
    monthrange(2024, 13)
except calendar.IllegalMonthError as e:
    print("IllegalMonthError", e)
