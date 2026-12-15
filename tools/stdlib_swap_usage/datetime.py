import datetime as dt
from datetime import date, datetime, time, timedelta, timezone
d = date(2024, 2, 29)
print(d, repr(d), d.year, d.month, d.day, d.weekday(), d.isoweekday(), d.isocalendar(), d.toordinal())
print(d + timedelta(days=366), d - timedelta(days=60), d - date(2023, 12, 25), d.replace(year=2023, day=28))
print(d.isoformat(), d.strftime("%A %d %B %Y %j %U"), d.ctime(), format(d, "%Y/%m/%d"), str(d))
print(date.fromisoformat("2021-03-04"), date.fromordinal(738000), date.fromisocalendar(2024, 10, 3), date(2024, 1, 1) < d)
print(date.min, date.max, date.resolution)
t = time(13, 5, 9, 123456)
print(t, repr(t), t.isoformat(), t.isoformat("milliseconds"), t.replace(hour=1), t.strftime("%H:%M:%S.%f %p %I"))
print(time.fromisoformat("10:11:12.5"), time.min, time.max)
dtm = datetime(2023, 12, 31, 23, 59, 58, 999999)
print(dtm, repr(dtm), dtm + timedelta(seconds=2), dtm - datetime(2023, 1, 1), dtm.date(), dtm.time())
print(dtm.isoformat(), dtm.isoformat(" ", "seconds"), dtm.strftime("%Y-%m-%dT%H:%M:%S.%f"), dtm.timetuple()[:6], dtm.ctime())
print(datetime.fromisoformat("2020-05-06T07:08:09"), datetime.strptime("2022-07-04 18:30", "%Y-%m-%d %H:%M"))
print(datetime.combine(d, t), dtm.replace(microsecond=0), dtm.toordinal(), dtm.weekday())
utc = timezone.utc
aware = datetime(2024, 6, 1, 12, 0, tzinfo=utc)
est = timezone(timedelta(hours=-5), "EST")
print(aware, aware.astimezone(est), aware.utcoffset(), aware.tzname(), est.tzname(None), aware.isoformat())
print(aware.timestamp(), datetime.fromtimestamp(86400 * 365, utc), datetime.fromisoformat("2024-01-01T00:00:00+02:00"))
print(aware == aware.astimezone(est), aware - aware.astimezone(est), hash(aware) == hash(aware.astimezone(est)))
td = timedelta(days=1, hours=2, minutes=3, seconds=4, microseconds=5)
print(td, repr(td), td.total_seconds(), td * 2, td / 2, td // timedelta(hours=1), -td, abs(-td), td.days, td.seconds, td.microseconds)
print(timedelta(weeks=1) + timedelta(milliseconds=1500), timedelta.min, timedelta.max, divmod(td, timedelta(hours=5)))
print(dt.MINYEAR, dt.MAXYEAR, dt.UTC, sorted([date(2020, 1, 2), date(2019, 5, 6), date(2021, 1, 1)])[0])
for bad in (lambda: date(2023, 2, 30), lambda: datetime(2020, 1, 1, 24), lambda: date.fromisoformat("bad"),
            lambda: time(25), lambda: timedelta(days=1) / 0, lambda: date(2020, 1, 1) + date(2020, 1, 1)):
    try:
        bad()
    except Exception as e:
        print(type(e).__name__, e)
