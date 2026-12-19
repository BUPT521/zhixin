import json
import unittest

from stream_stats import histogram, summarize


class StreamSummaryTest(unittest.TestCase):
    def test_routes_and_distributions(self):
        row = dict(msg="stream_stats", provider="p", model="m", upstream_model="a",
                   result="completed", recoveries=1, wait_canceled=0, compactions=1,
                   overflows=0, text_runes=120, span_us=500000, tail_us=1000,
                   gaps=histogram(), waits=histogram())
        row["waits"].update(Count=1, TotalUS=3000, MaxUS=3000, Bins=[0, 1, 0, 0, 0, 0])
        lines = ["unrelated", "{}", json.dumps(row), json.dumps(dict(row, tail_us=1001)),
                 json.dumps(dict(row, upstream_model="b", tail_us=None, span_us=0,
                                 result="prelude_limit", overflows=1, text_runes=0))]
        a, b = summarize(lines)
        self.assertEqual(a["attempts"], 2)
        self.assertEqual(a["results"], {"completed": 2})
        self.assertEqual(a["runes_per_second"], 240)
        self.assertEqual(a["tail"]["Bins"], [1, 1, 0, 0, 0, 0])
        self.assertEqual(a["waits"], dict(Count=2, TotalUS=6000, MaxUS=3000,
                                         Bins=[0, 2, 0, 0, 0, 0]))
        self.assertEqual(b["tail"]["Count"], 0)
        self.assertEqual(b["overflows"], 1)
        self.assertIsNone(b["runes_per_second"])
