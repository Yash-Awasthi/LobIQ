# The no-JavaScript report list the studio server injects. Run: py -3 studio/test_noscript.py
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import server  # noqa: E402


def row(strategy, symbol, label, total, sharpe, dsr):
    return {"strategy": strategy, "symbol": symbol, "label": label,
            "summary": {"total_usd": total}, "sharpe_annual": sharpe, "dsr": dsr}


class NoScript(unittest.TestCase):
    def test_lists_every_row_sorted_by_sharpe(self):
        h = server.noscript_html([row("low", "QRSIM", "one", "100.5", 1.0, 0.2),
                                  row("high", "QRSIM", "two", "2000.00", 3.0, 0.9)])
        self.assertIn("<noscript>", h)
        self.assertIn("<table>", h)
        self.assertEqual(h.count("<tr><td>"), 2)
        self.assertLess(h.index("high</td>"), h.index("low</td>"))
        self.assertIn("2,000.00", h)
        self.assertIn("3.00", h)

    def test_escapes_every_value(self):
        h = server.noscript_html([row("<x>", "S", "a&b", "1", 0, 0)])
        self.assertIn("&lt;x&gt;", h)
        self.assertIn("a&amp;b", h)
        self.assertNotIn("<x>", h)

    def test_caps_at_fifty_and_says_so(self):
        h = server.noscript_html([row("s%d" % i, "Q", "r", str(i), i, 0) for i in range(60)])
        self.assertEqual(h.count("<tr><td>"), 50)
        self.assertIn("Showing 50 of 60", h)

    def test_empty(self):
        h = server.noscript_html([])
        self.assertIn("No reports yet.", h)
        self.assertNotIn("<table>", h)


if __name__ == "__main__":
    unittest.main(verbosity=2)