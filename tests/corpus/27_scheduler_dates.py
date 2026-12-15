"""Scheduling with datetime: recurring events (daily, weekly on given days,
monthly on the n-th weekday), business-day arithmetic with holidays,
meeting slots across fixed-offset time zones, conflict detection, ISO
weeks, durations, and parsing/formatting round trips.
"""
from dataclasses import dataclass, field
from datetime import date, datetime, time, timedelta, timezone
import bisect
import calendar

UTC = timezone.utc
MONTEVIDEO = timezone(timedelta(hours=-3), "UYT")
BERLIN = timezone(timedelta(hours=1), "CET")
TOKYO = timezone(timedelta(hours=9), "JST")
HOLIDAYS = {date(2026, 1, 1), date(2026, 1, 6), date(2026, 2, 16), date(2026, 2, 17), date(2026, 4, 2), date(2026, 4, 3)}


@dataclass(order=True)
class Event:
    start: datetime
    end: datetime
    title: str = field(compare=False)
    tz: timezone = field(compare=False, default=UTC)

    @property
    def duration(self):
        return self.end - self.start

    def overlaps(self, other):
        return self.start < other.end and other.start < self.end

    def local(self):
        s, e = self.start.astimezone(self.tz), self.end.astimezone(self.tz)
        return f"{s:%a %d %b %H:%M}-{e:%H:%M} {s.tzname()}"


def daily(start, count, step=1):
    for k in range(count):
        yield start + timedelta(days=k * step)


def weekly(start, weekdays, until):
    d = start
    while d <= until:
        if d.weekday() in weekdays:
            yield d
        d += timedelta(days=1)


def nth_weekday(year, month, weekday, n):
    """The n-th (1-based; -1 = last) given weekday of a month."""
    days = [d for d in calendar.Calendar().itermonthdates(year, month) if d.month == month and d.weekday() == weekday]
    return days[n - 1] if n > 0 else days[n]


def monthly_nth(year, months, weekday, n):
    for m in months:
        yield nth_weekday(year, m, weekday, n)


def is_business_day(d):
    return d.weekday() < 5 and d not in HOLIDAYS


def add_business_days(d, n):
    step = 1 if n >= 0 else -1
    left = abs(n)
    while left:
        d += timedelta(days=step)
        if is_business_day(d):
            left -= 1
    return d


def business_days_between(a, b):
    return sum(1 for k in range((b - a).days) if is_business_day(a + timedelta(days=k + 1)))


def free_slots(events, day_start, day_end, minimum):
    busy = sorted((e.start.astimezone(UTC), e.end.astimezone(UTC)) for e in events if e.end > day_start and e.start < day_end)
    slots = []
    cursor = day_start
    for s, e in busy:
        if s - cursor >= minimum:
            slots.append((cursor, s))
        cursor = max(cursor, e)
    if day_end - cursor >= minimum:
        slots.append((cursor, day_end))
    return slots


def human(td):
    total = int(td.total_seconds())
    sign = "-" if total < 0 else ""
    total = abs(total)
    days, rem = divmod(total, 86400)
    hours, rem = divmod(rem, 3600)
    minutes = rem // 60
    parts = [f"{days}d"] if days else []
    parts += [f"{hours}h"] if hours else []
    parts += [f"{minutes}m"] if minutes or not parts else []
    return sign + " ".join(parts)


def main():
    standups = [datetime.combine(d, time(9, 30), MONTEVIDEO) for d in weekly(date(2026, 3, 2), {0, 2, 4}, date(2026, 3, 15))]
    print("standups:", [f"{d:%d/%m %a}" for d in standups])
    print("sprints:", [f"{d:%d %b}" for d in daily(date(2026, 1, 5), 6, step=14)])
    print("first Mondays:", [str(d) for d in monthly_nth(2026, range(1, 7), calendar.MONDAY, 1)])
    print("last Fridays:", [str(d) for d in monthly_nth(2026, range(1, 4), calendar.FRIDAY, -1)])
    start = date(2025, 12, 30)
    print("+10 business days:", add_business_days(start, 10), "| -3:", add_business_days(date(2026, 2, 18), -3))
    print("business days Feb:", business_days_between(date(2026, 1, 31), date(2026, 2, 28)))

    events = [
        Event(datetime(2026, 3, 10, 13, 0, tzinfo=UTC), datetime(2026, 3, 10, 14, 0, tzinfo=UTC), "Design review", BERLIN),
        Event(datetime(2026, 3, 10, 9, 0, tzinfo=MONTEVIDEO), datetime(2026, 3, 10, 9, 45, tzinfo=MONTEVIDEO), "Planning", MONTEVIDEO),
        Event(datetime(2026, 3, 10, 22, 30, tzinfo=TOKYO), datetime(2026, 3, 11, 0, 0, tzinfo=TOKYO), "Sync with Tokyo", TOKYO),
        Event(datetime(2026, 3, 10, 18, 0, tzinfo=UTC), datetime(2026, 3, 10, 19, 30, tzinfo=UTC), "1:1", MONTEVIDEO),
        Event(datetime(2026, 3, 10, 12, 30, tzinfo=MONTEVIDEO), datetime(2026, 3, 10, 13, 30, tzinfo=MONTEVIDEO), "Lunch talk", MONTEVIDEO),
    ]
    events.sort()
    for e in events:
        print(f"  {e.start.astimezone(UTC):%H:%M}Z {e.title:<16} {human(e.duration):>7}  local {e.local()}")
    conflicts = [(a.title, b.title) for i, a in enumerate(events) for b in events[i + 1:] if a.overlaps(b)]
    print("conflicts:", conflicts)
    day_start = datetime(2026, 3, 10, 11, 0, tzinfo=UTC)
    day_end = datetime(2026, 3, 10, 21, 0, tzinfo=UTC)
    for s, e in free_slots(events, day_start, day_end, timedelta(minutes=30)):
        print(f"  free {s:%H:%M}-{e:%H:%M}Z ({human(e - s)}) = {s.astimezone(MONTEVIDEO):%H:%M} UYT / {s.astimezone(TOKYO):%H:%M} JST")
    starts = [e.start for e in events]
    probe = datetime(2026, 3, 10, 16, 0, tzinfo=UTC)
    print("next after 16:00Z:", events[bisect.bisect_left(starts, probe)].title)

    stamp = "2026-03-10T09:15:00-03:00"
    parsed = datetime.fromisoformat(stamp)
    print("parsed:", parsed, parsed.utcoffset(), parsed.astimezone(UTC).isoformat(), parsed.isoformat() == stamp)
    print("strptime:", datetime.strptime("10/Mar/2026 07:05:09", "%d/%b/%Y %H:%M:%S").strftime("%Y-%m-%d %I:%M:%S %p %j"))
    d = date(2026, 12, 31)
    print("iso week:", d.isocalendar(), date(2027, 1, 1).isocalendar()[1], date.fromisocalendar(2026, 53, 4))
    print("ordinal:", d.toordinal(), date.fromordinal(d.toordinal() - 365), d.replace(month=2, day=28) + timedelta(days=1))
    print("durations:", human(timedelta(days=2, hours=3, minutes=4)), human(timedelta(minutes=-90)), human(timedelta(0)),
          timedelta(hours=36) // timedelta(hours=7), timedelta(hours=36) % timedelta(hours=7), timedelta(weeks=1) / 3)
    ages = {"ada": date(1815, 12, 10), "grace": date(1906, 12, 9)}
    today = date(2026, 3, 10)
    for name, born in ages.items():
        years = today.year - born.year - ((today.month, today.day) < (born.month, born.day))
        print(f"{name}: born {born:%A %d %B %Y}, would be {years}")


if __name__ == "__main__":
    main()
