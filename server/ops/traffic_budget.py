"""Check today's Nginx egress against the operator's daily byte budget."""
import argparse
from collections import Counter
from datetime import datetime, timedelta, timezone
import sys

SITE_TIME = timezone(timedelta(hours=8))


def check(lines, day, budget):
    sent = Counter()
    for line in lines:
        stamp, group, _, _, outbound, _ = line.split()
        finished = datetime.fromisoformat(stamp)
        if finished.tzinfo is None or not outbound.isdecimal():
            raise ValueError("invalid traffic record")
        if finished.astimezone(SITE_TIME).date() == day:
            sent[group] += int(outbound)
    if not sent:
        raise ValueError("no current traffic data")
    total = sum(sent.values())
    level = next((n for n in (100, 90, 70) if total * 100 >= budget * n), 0)
    return level, total, sent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("daily_bytes", type=int)
    args = parser.parse_args()
    if args.daily_bytes <= 0:
        parser.error("daily_bytes must be positive")
    day = datetime.now(SITE_TIME).date()
    try:
        level, total, sent = check(sys.stdin, day, args.daily_bytes)
    except (ValueError, OSError, OverflowError):
        print("UNKNOWN: missing or invalid Nginx traffic data", file=sys.stderr)
        return 3
    print(f"day={day} threshold={level}% sent={total} budget={args.daily_bytes}"
          f" package={sent['package']} file={sent['file']} sync={sent['sync']}")
    return 2 if level >= 90 else 1 if level else 0


if __name__ == "__main__":
    sys.exit(main())
