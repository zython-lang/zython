"""Web server log analysis: generates a deterministic access log, parses it
with regular expressions, and reports traffic by hour, status, path and
client, response-time percentiles, suspicious clients and sessions.
"""
import re
import random
from collections import Counter, defaultdict, deque, namedtuple
from datetime import datetime, timedelta
import statistics

LINE_RE = re.compile(
    r'(?P<ip>\d{1,3}(?:\.\d{1,3}){3}) - (?P<user>\S+) \[(?P<when>[^\]]+)\] '
    r'"(?P<method>[A-Z]+) (?P<path>\S+) HTTP/(?P<ver>[\d.]+)" '
    r'(?P<status>\d{3}) (?P<size>\d+|-) (?P<ms>\d+)ms "(?P<agent>[^"]*)"'
)

Hit = namedtuple("Hit", "ip user when method path status size ms agent")

PATHS = ["/", "/index.html", "/about", "/api/items", "/api/items/42", "/api/login",
         "/static/app.js", "/static/style.css", "/admin", "/wp-login.php", "/search?q=zython"]
AGENTS = ["Mozilla/5.0 (X11; Linux x86_64)", "curl/8.4.0", "Googlebot/2.1", "python-requests/2.31"]


def generate(n, seed=7):
    rnd = random.Random(seed)
    start = datetime(2026, 3, 14, 6, 0, 0)
    ips = [f"10.0.{rnd.randrange(4)}.{rnd.randrange(1, 40)}" for _ in range(25)] + ["203.0.113.66"]
    lines = []
    t = start
    for k in range(n):
        t += timedelta(seconds=rnd.randrange(1, 90))
        ip = rnd.choice(ips)
        if ip == "203.0.113.66":
            path = rnd.choice(["/admin", "/wp-login.php", "/api/login"])
            status = 401 if path != "/wp-login.php" else 404
        else:
            path = rnd.choice(PATHS[:8] + ["/search?q=zython"])
            status = rnd.choices([200, 304, 404, 500], weights=[80, 10, 7, 3])[0]
        method = "POST" if path == "/api/login" else "GET"
        size = "-" if status == 304 else str(rnd.randrange(200, 90000))
        ms = int(rnd.expovariate(1 / 40)) + 1
        user = "alice" if ip.endswith(".7") and status == 200 else "-"
        agent = rnd.choice(AGENTS)
        stamp = t.strftime("%d/%b/%Y:%H:%M:%S +0000")
        lines.append(f'{ip} - {user} [{stamp}] "{method} {path} HTTP/1.1" {status} {size} {ms}ms "{agent}"')
        if k % 97 == 13:
            lines.append("garbage line that does not parse")
    return lines


def parse(lines):
    hits, bad = [], 0
    for line in lines:
        m = LINE_RE.match(line)
        if not m:
            bad += 1
            continue
        d = m.groupdict()
        when = datetime.strptime(d["when"], "%d/%b/%Y:%H:%M:%S %z")
        size = 0 if d["size"] == "-" else int(d["size"])
        hits.append(Hit(d["ip"], d["user"], when, d["method"], d["path"], int(d["status"]), size, int(d["ms"]), d["agent"]))
    return hits, bad


def percentile(sorted_vals, p):
    if not sorted_vals:
        return 0
    k = (len(sorted_vals) - 1) * p / 100
    lo = int(k)
    hi = min(lo + 1, len(sorted_vals) - 1)
    return sorted_vals[lo] + (sorted_vals[hi] - sorted_vals[lo]) * (k - lo)


def sessions(hits, gap=timedelta(minutes=10)):
    by_ip = defaultdict(list)
    for h in hits:
        by_ip[h.ip].append(h.when)
    count = 0
    longest = (None, timedelta(0))
    for ip, times in by_ip.items():
        times.sort()
        begin = prev = times[0]
        for t in times[1:]:
            if t - prev > gap:
                count += 1
                if prev - begin > longest[1]:
                    longest = (ip, prev - begin)
                begin = t
            prev = t
        count += 1
        if prev - begin > longest[1]:
            longest = (ip, prev - begin)
    return count, longest


def suspicious(hits, window=timedelta(minutes=30), limit=5):
    flagged = {}
    recent = defaultdict(deque)
    for h in sorted(hits, key=lambda h: h.when):
        if h.status not in (401, 403, 404):
            continue
        q = recent[h.ip]
        q.append(h.when)
        while q and h.when - q[0] > window:
            q.popleft()
        if len(q) >= limit and h.ip not in flagged:
            flagged[h.ip] = h.when
    return flagged


def bar(n, scale):
    return "#" * max(1, round(n / scale)) if n else ""


def report(hits, bad):
    print(f"parsed {len(hits)} hits, skipped {bad} malformed line(s)")
    first, last = min(h.when for h in hits), max(h.when for h in hits)
    print(f"span: {first:%Y-%m-%d %H:%M} .. {last:%H:%M} ({(last - first).total_seconds() / 3600:.1f} h)")

    print("\nby hour")
    hours = Counter(h.when.hour for h in hits)
    peak = max(hours.values())
    for hour in sorted(hours):
        print(f"  {hour:02d}:00 {hours[hour]:4d} {bar(hours[hour], peak / 30)}")

    print("\nby status")
    for status, n in sorted(Counter(h.status for h in hits).items()):
        print(f"  {status} {n:4d} {n / len(hits):6.1%}")

    print("\ntop paths")
    paths = Counter(h.path.split("?")[0] for h in hits)
    for path, n in paths.most_common(5):
        print(f"  {path:<20} {n}")

    print("\ntop clients by bytes")
    sent = defaultdict(int)
    for h in hits:
        sent[h.ip] += h.size
    for ip, size in sorted(sent.items(), key=lambda kv: (-kv[1], kv[0]))[:5]:
        print(f"  {ip:<15} {size / 1024:9.1f} KiB")

    ms = sorted(h.ms for h in hits)
    print("\nresponse time (ms): min {} p50 {:.1f} p90 {:.1f} p99 {:.1f} max {} mean {:.2f} stdev {:.2f}".format(
        ms[0], percentile(ms, 50), percentile(ms, 90), percentile(ms, 99), ms[-1],
        statistics.mean(ms), statistics.pstdev(ms)))

    slow = [h for h in hits if h.ms > percentile(ms, 99)]
    print(f"slowest: {', '.join(f'{h.path}={h.ms}' for h in sorted(slow, key=lambda h: -h.ms)[:3])}")

    errors = defaultdict(Counter)
    for h in hits:
        if h.status >= 500:
            errors[h.path.split('?')[0]][h.when.hour] += 1
    print("\n5xx by path:", {p: dict(sorted(c.items())) for p, c in sorted(errors.items())})

    agents = Counter(h.agent.split("/")[0] for h in hits)
    print("agents:", ", ".join(f"{a}={n}" for a, n in sorted(agents.items())))

    n, (ip, span) = sessions(hits)
    print(f"sessions: {n}; longest {span} from {ip}")
    for ip, when in sorted(suspicious(hits).items()):
        print(f"suspicious: {ip} since {when:%H:%M:%S}")

    logged = sorted({h.user for h in hits if h.user != "-"})
    print("users:", logged)
    methods = Counter(h.method for h in hits)
    print("methods:", sorted(methods.items()))


def main():
    lines = generate(1200)
    hits, bad = parse(lines)
    report(hits, bad)


if __name__ == "__main__":
    main()
