"""按来源、公开模型和上游模型汇总 journalctl -o cat 输出的流式统计。"""

import json
import sys
from collections import Counter

LIMITS_US = (1000, 10000, 50000, 200000, 1000000)
COUNTS = ("recoveries", "wait_canceled", "compactions", "overflows", "text_runes", "span_us")


def histogram():
    return {"Count": 0, "TotalUS": 0, "MaxUS": 0, "Bins": [0] * (len(LIMITS_US) + 1)}


def merge(target, sample):
    target["Count"] += sample["Count"]
    target["TotalUS"] += sample["TotalUS"]
    target["MaxUS"] = max(target["MaxUS"], sample["MaxUS"])
    for index, value in enumerate(sample["Bins"]):
        target["Bins"][index] += value


def summarize(lines):
    groups = {}
    for line in lines:
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            continue
        if not isinstance(row, dict) or row.get("msg") != "stream_stats":
            continue
        key = (row["provider"], row["model"], row["upstream_model"])
        if key not in groups:
            groups[key] = dict(provider=key[0], model=key[1], upstream_model=key[2],
                               attempts=0, results=Counter(), gaps=histogram(),
                               waits=histogram(), tail=histogram(), **dict.fromkeys(COUNTS, 0))
        group = groups[key]
        group["attempts"] += 1
        group["results"][row["result"]] += 1
        for name in COUNTS:
            group[name] += row[name]
        for name in ("gaps", "waits"):
            merge(group[name], row[name])
        delay = row["tail_us"]
        if delay is not None:
            tail = group["tail"]
            tail["Count"] += 1
            tail["TotalUS"] += delay
            tail["MaxUS"] = max(delay, tail["MaxUS"])
            tail["Bins"][sum(delay > limit for limit in LIMITS_US)] += 1

    for key in sorted(groups):
        group = groups[key]
        span = group["span_us"]
        group["runes_per_second"] = round(group["text_runes"] * 1_000_000 / span, 2) if span else None
        yield group


if __name__ == "__main__":
    for summary in summarize(sys.stdin):
        print(json.dumps(summary, ensure_ascii=False))
