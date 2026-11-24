"""Proof for the studio results row: render every docs/results document and read nothing else.

No browser: it renders the markdown directly and talks to the real handler over loopback. Run it with
`py -3 studio/test_results.py` from the repository root.
"""

import glob
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import render  # noqa: E402
import server  # noqa: E402

DOCS = os.path.join(server.ROOT, "docs", "results")
HTTPD = None
PORT = 0


def doc_names():
    return sorted(os.path.basename(p) for p in glob.glob(os.path.join(DOCS, "*.md")))


def ensure_server():
    """One handler on a loopback port for the request tests, started on first use."""
    global HTTPD, PORT
    if HTTPD is None:
        HTTPD = server.ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
        PORT = HTTPD.server_address[1]
        threading.Thread(target=HTTPD.serve_forever, daemon=True).start()
    return PORT


def send(path):
    """GET a path from a handler on a loopback port; return status, content type, body."""
    port = ensure_server()
    try:
        with urllib.request.urlopen("http://127.0.0.1:%d%s" % (port, path), timeout=10) as r:
            return r.status, r.headers.get("Content-Type", ""), r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", "replace")
        e.close()
        return e.code, e.headers.get("Content-Type", ""), body


class RenderEveryDocument(unittest.TestCase):
    def test_every_markdown_file_renders_with_its_title_as_h1(self):
        names = doc_names()
        self.assertTrue(names, "no docs/results/*.md found")
        for name in names:
            with open(os.path.join(DOCS, name), encoding="utf-8") as f:
                src = f.read()
            body = render.document(src)  # must not raise
            first = next(line for line in src.splitlines() if line.startswith("# "))
            self.assertIn("<h1>%s</h1>" % render.plain(first[2:]), body, name)

    def test_a_rtl_table_row_becomes_td_cells(self):
        with open(os.path.join(DOCS, "rtl-throughput.md"), encoding="utf-8") as f:
            body = render.document(f.read())
        self.assertIn("<td>throughput at 250 MHz</td><td>49.4 Mframes/s</td>", body)
        self.assertIn("<td><code>fpga/itch_rtl_test.cpp</code>", body)

    def test_a_table_row_with_code_cells_keeps_its_columns(self):
        with open(os.path.join(DOCS, "findings.md"), encoding="utf-8") as f:
            body = render.document(f.read())
        self.assertIn("<td>synthetic S010725 (gen_day seed 7)</td><td><code>e18bce12ea55eca3</code></td>", body)

    def test_markup_in_a_document_is_escaped(self):
        body = render.document("# t\n\n<script>alert(1)</script>\n\n[x](javascript:alert(1))\n")
        self.assertNotIn("<script>", body)
        self.assertNotIn("javascript:", body)
        self.assertIn("&lt;script&gt;", body)


class RefuseOutsidePaths(unittest.TestCase):
    def test_a_traversal_name_is_a_400(self):
        for name in ("../plan.md", "../../etc/passwd", "..\\..\\plan.md"):
            self.assertRaises(server.BadRequest, server.read_result, name)

    def test_an_absolute_name_is_a_400(self):
        for name in ("/etc/passwd", "C:\\Windows\\win.ini", "C:/Windows/win.ini"):
            self.assertRaises(server.BadRequest, server.read_result, name)

    def test_a_traversal_or_absolute_request_reaches_no_file(self):
        outside = tempfile.NamedTemporaryFile("w", suffix=".md", delete=False, encoding="utf-8")
        outside.write("# sentinel outside docs/results\n")
        outside.close()
        try:
            sentinel = outside.name
            for path in (sentinel, "../" + os.path.basename(sentinel), "../../plan.md"):
                code, _, body = send("/api/results/" + urllib.parse.quote(path))
                self.assertIn(code, (400, 404), path)
                self.assertNotIn("sentinel outside", body, path)
        finally:
            os.unlink(sentinel)

    def test_a_name_not_in_the_directory_is_a_404(self):
        self.assertIsNone(server.result_path("not-a-result.md"))
        self.assertEqual(send("/api/results/not-a-result.md")[0], 404)


class ReportPage(unittest.TestCase):
    def test_a_backtest_report_is_served_as_sandboxed_html(self):
        tmp = tempfile.mkdtemp(prefix="lobiq-report-")
        run = os.path.join(tmp, "20260101T000000")
        os.makedirs(run)
        with open(os.path.join(run, "report.html"), "w", encoding="utf-8") as f:
            f.write("<!doctype html><title>synthetic run</title><p>totals</p>")
        with open(os.path.join(run, "summary.csv"), "w", encoding="utf-8") as f:
            f.write("key,value\n")
        old = server.TREES["reports"]
        server.TREES["reports"] = tmp
        try:
            code, ctype, body = send("/api/reportpage?path=/files/reports/20260101T000000/report.html")
            self.assertEqual(code, 200)
            self.assertTrue(ctype.startswith("text/html"), ctype)
            self.assertIn("synthetic run", body)
            # Only a report.html from a served tree, and never from outside it.
            self.assertEqual(send("/api/reportpage?path=/files/reports/20260101T000000/summary.csv")[0], 404)
            self.assertEqual(send("/api/reportpage?path=/files/reports/../../../etc/passwd")[0], 404)
        finally:
            server.TREES["reports"] = old

    def test_the_results_api_lists_the_documents(self):
        code, ctype, body = send("/api/results")
        self.assertEqual(code, 200)
        self.assertIn("application/json", ctype)
        self.assertIn('"name": "rtl-throughput.md"', body)
        self.assertIn('"title": "RTL parser throughput and latency"', body)

    def test_a_document_api_returns_rendered_html(self):
        code, ctype, body = send("/api/results/rtl-throughput.md")
        self.assertEqual(code, 200)
        self.assertTrue(ctype.startswith("text/html"), ctype)
        self.assertIn("<h1>RTL parser throughput and latency</h1>", body)


if __name__ == "__main__":
    try:
        PROG = unittest.main(exit=False, verbosity=1)
    finally:
        if HTTPD is not None:
            HTTPD.shutdown()
            HTTPD.server_close()
    if PROG.result.wasSuccessful():
        print("OK: %d docs/results/*.md rendered, each title an <h1>, table cells <td>, "
              "traversal refused, report.html served as sandboxed text/html" % len(doc_names()))
    sys.exit(0 if PROG.result.wasSuccessful() else 1)
