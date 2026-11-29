"""Tests for lobiq studio: the metrics, and the server driving scripts/lobiq.

Without arguments the server runs against stub tools. With a directory of built tools
(python3 studio/test_studio.py build/release/apps) it also runs end to end on a synthetic Nasdaq day
and checks the backtest totals the demos pin.
"""

import json
import math
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
REAL_BIN = os.path.abspath(sys.argv.pop(1)) if len(sys.argv) > 1 and os.path.isdir(sys.argv[1]) else None
TMP = tempfile.mkdtemp(prefix="studio-test-").replace(os.sep, "/")
DATA = TMP + "/data"
os.makedirs(DATA + "/live/20261012T172311")
STUB = TMP + "/bin"
os.makedirs(STUB)

# A tool set whose first tool never returns, for the process-lifecycle cases: the run can only stop
# if something stops it, and the thing it stops is a grandchild (lobiq -> all.sh -> tool).
SLOW = TMP + "/slow"

# A run that streams progress and names a report, for the restart case: long enough that two runs are
# in the queue at once, and its report is under LOBIQ_DATA so a restored run can open it.
QUEUE = TMP + "/queue"
QUEUE_REPORT = DATA + "/reports/paper-queue"

STUBS = {
    # Writes a report the way itch_backtest does; the PnL path rises 10 a minute with a dip.
    "itch_backtest": r"""#!/usr/bin/env bash
[ $# -lt 3 ] && { printf 'strategies:\n  naive                joins the touch\n  dp:<arg>             DP policy\nvenue keys: tick\n' >&2; exit 2; }
for ((i=1; i<=$#; i++)); do [ "${!i}" = --report ] && { j=$((i+1)); dir=${!j}; }; done
mkdir -p "$dir"
printf 'key,value\ntotal_usd,40.00\nspread_usd,55.00\ninventory_usd,-5.00\nfees_usd,-10.00\nadverse_usd,-3.00\nfills,4\norders,9\ncancels,5\nrejects,0\nvolume_shares,400\nend_inventory,0\nmax_abs_inventory,100\nfills_during_cancel,0\ndiverted_shares,0\nthrough_fills,0\nhidden_fills,0\nevents,1000\n' > "$dir/summary.csv"
printf 'minute,total_usd\n0,10\n1,20\n2,5\n3,30\n4,40\n' > "$dir/pnl_minutes.csv"
printf 'ts_ns,signed_shares,price,maker\n1,100,100000,1\n2,-100,100100,1\n3,100,100050,0\n4,-100,100150,1\n' > "$dir/fills.csv"
echo "<title>Backtest: $3 on $2</title>" > "$dir/report.html"
echo "total_usd	40.00"
echo "report: $dir/report.html" >&2
""",
    "itch_book": r"""#!/usr/bin/env bash
echo "$2 at $3: 7 orders resting; last message 09:59:59.000000001; replayed 12 messages from the open"
echo "  side     price       shares"
echo "  ask   100.0200         300"
echo "  ask   100.0300         500"
echo "  bid   100.0100         200"
echo "  bid   100.0000         900"
""",
    # Lists quoters on an unknown name; a replay writes the paper report pm_exec writes.
    "pm_exec": r"""#!/usr/bin/env bash
for ((i=1; i<=$#; i++)); do
  j=$((i+1))
  [ "${!i}" = --quoter ] && [ "${!j}" = "?" ] && { printf 'unknown quoter ?; registered:\n  logit_as     AS in logit units\n  skew         example\n' >&2; exit 2; }
  [ "${!i}" = --report ] && dir=${!j}
done
mkdir -p "$dir"
printf 'key,value\nledger_pnl_usd,"-12.50"\norders,"40"\nmaker_fills,"7"\ndecision_hash_v2,"0123456789abcdef"\n' > "$dir/summary.csv"
echo "<title>Paper execution replay</title>args: $*" > "$dir/report.html"
echo "exec orders 40 ledger_pnl_usd -12.50" >&2
""",
    "itch_markov": r"""#!/usr/bin/env bash
echo '{"symbol":"'$2'","buckets":2,"max_spread":1,"split":"12:45","events":9,"states":[{"id":0,"spread":1,"imb_lo":0,"imb_hi":0.5,"time_share":0.4,"up":1,"down":3,"p_up":0.25},{"id":1,"spread":1,"imb_lo":0.5,"imb_hi":1,"time_share":0.6,"up":3,"down":1,"p_up":0.75}],"transitions":[[0,1,5],[1,0,4]],"test":{"moves":10,"hits":7,"hit_rate":0.7,"baseline":0.5},"args":"'"$*"'"}'
""",
    "options": "#!/usr/bin/env bash\nprintf '# %s\\n\\n| Model | price |\\n|---|---|\\n| Black-Scholes | 4.7594 |\\n' \"$*\"\n",
    "itch_surveil": "#!/usr/bin/env bash\nprintf '# Surveillance report\\n\\n## Summary\\n\\n| | Candidates |\\n|---|---|\\n| Spoofing | 0 |\\n'\n",
}


def write_stub_set(directory, endless=None):
    """Write the stub tools into `directory`; with `endless`, that tool never returns."""
    os.makedirs(directory, exist_ok=True)
    for name, body in STUBS.items():
        p = os.path.join(directory, name)
        with open(p, "w", newline="\n") as f:
            f.write(body)
        os.chmod(p, os.stat(p).st_mode | stat.S_IEXEC)
    if endless:
        p = os.path.join(directory, endless)
        with open(p, "w", newline="\n") as f:
            f.write("#!/usr/bin/env bash\nfor i in $(seq 1 600); do echo tick $i; sleep 0.1; done\n")
        os.chmod(p, 0o755)


def write_stubs():
    write_stub_set(STUB)
    store = DATA + "/store-S010125-v50"
    os.makedirs(store)
    for s in ("QRSIM", "QRALT"):
        open(f"{store}/{s}.idx", "w").close()


if REAL_BIN:
    os.environ["LOBIQ_BIN"] = REAL_BIN
    store = DATA + "/store-S010125-v50"
    gen = subprocess.Popen([REAL_BIN + "/gen_day", "7", "390"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    subprocess.run([REAL_BIN + "/ingest", store], stdin=gen.stdout, check=True, capture_output=True)
    gen.wait()
    subprocess.run([REAL_BIN + "/checkpoint", store], check=True, capture_output=True)
else:
    write_stubs()
    os.environ["LOBIQ_BIN"] = STUB
os.environ["LOBIQ_DATA"] = DATA
# The tools a normal run uses, real or stub. The restart case hands this to the fresh process it
# starts: the per-case stubs in setUp are endless by design, so inheriting those would never finish.
SUITE_BIN = os.environ["LOBIQ_BIN"]
# The lifecycle set, built either way: the same stubs with the tool `lobiq demo` reaches first made
# endless. It is a plain child of all.sh, so stopping the shell alone leaves it running with the pipe.
write_stub_set(SLOW, endless="itch_backtest")
os.environ.pop("LOBIQ_REPORTS", None)

sys.path.insert(0, HERE)
import metrics  # noqa: E402
import server  # noqa: E402

server.TREES["out"] = TMP + "/out"
server.OUT = TMP + "/out"
SRV = server.ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
threading.Thread(target=SRV.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{SRV.server_address[1]}"


def _page_token():
    """The token the server renders into its own page, exactly how the UI gets it."""
    with urllib.request.urlopen(BASE + "/", timeout=30) as r:
        m = re.search(rb'name="lobiq-token" content="([^"]+)"', r.read())
    assert m, "index.html carried no capability token"
    return m.group(1).decode()


TOKEN = _page_token()


def call(path, body=None, headers=None, raw=False):
    h = {"Content-Type": "application/json"} if body is not None else {}
    # Every mutation in these tests carries the page's capability token, as the UI does; a test that
    # wants the refusal passes its own X-Lobiq-Token (or none) through headers.
    if body is not None:
        h["X-Lobiq-Token"] = TOKEN
    h.update(headers or {})
    req = urllib.request.Request(BASE + path, data=None if body is None else json.dumps(body).encode(), headers=h)
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            data = r.read()
            return r.status, data if raw else json.loads(data)
    except urllib.error.HTTPError as e:
        data = e.read()
        return e.code, data if raw else json.loads(data or b"{}")


def run_job(spec, timeout=300):
    code, job = call("/api/jobs", spec)
    assert code == 201, job
    end = time.time() + timeout
    while time.time() < end:
        _, v = call(f"/api/jobs/{job['id']}")
        if not v["running"]:
            return v
        time.sleep(0.1)
    raise AssertionError("job did not finish")


class Metrics(unittest.TestCase):
    def test_drawdown(self):
        self.assertEqual(metrics.drawdown([10, 20, 5, 30, 40]), (15, 1))
        self.assertEqual(metrics.drawdown([-5, -2]), (5, 2))

    def test_moments_of_symmetric_series(self):
        m, sd, skew, kurt = metrics.moments([-1, 1, -1, 1])
        self.assertEqual((m, skew, kurt), (0, 0, 1))
        self.assertAlmostEqual(sd, math.sqrt(4 / 3))

    def test_psr(self):
        self.assertAlmostEqual(metrics.psr(0, 100, 0, 3), 0.5)
        self.assertGreater(metrics.psr(0.3, 100, 0, 3), 0.99)
        self.assertLess(metrics.psr(0.3, 100, 0, 3, benchmark=0.5), 0.05)

    def test_more_trials_raise_the_hurdle(self):
        self.assertEqual(metrics.expected_max_sharpe([0.1]), 0)
        few = metrics.expected_max_sharpe([0.0, 0.1, 0.2])
        many = metrics.expected_max_sharpe([0.0, 0.1, 0.2] * 30)
        self.assertGreater(many, few)
        self.assertGreater(few, 0)

    def test_deflation_penalises_a_sweep(self):
        def run(drift):  # alternating +-1 minutes plus a drift, as a cumulative curve
            cum, x = [], 0.0
            for i in range(300):
                x += (1 if i % 2 else -1) + drift
                cum.append(x)
            return metrics.series_metrics(cum)
        alone = metrics.deflate([run(0.2)])[0]
        self.assertAlmostEqual(alone["dsr"], alone["psr"])
        sweep = metrics.deflate([run(d) for d in (0.0, 0.05, 0.1, 0.15, 0.2)])
        best = max(sweep, key=lambda r: r["sharpe_minute"])
        self.assertTrue(all(r["trials"] == 5 for r in sweep))
        self.assertGreater(best["psr"], 0.99)
        self.assertLess(best["dsr"], best["psr"])

    def test_block_bootstrap(self):
        lo, hi, p_loss = metrics.block_bootstrap([1.0] * 100)
        self.assertEqual((lo, hi, p_loss), (100, 100, 0))
        steps = [(-1) ** i * 5 + 0.5 for i in range(400)]
        lo, hi, p_loss = metrics.block_bootstrap(steps)
        self.assertLess(lo, sum(steps))
        self.assertGreater(hi, sum(steps))
        self.assertGreaterEqual(p_loss, 0)
        self.assertEqual(metrics.block_bootstrap(steps), (lo, hi, p_loss))  # fixed seed

    def test_fills(self):
        f = metrics.fill_metrics([(1, 100, 100000, True), (2, -100, 100100, True), (3, 100, 100050, False), (4, -100, 100150, True)])
        self.assertAlmostEqual(f["buy_vwap"], 10.0025)
        self.assertAlmostEqual(f["captured_spread"], 0.01)
        self.assertEqual(f["maker_share"], 0.75)


class Security(unittest.TestCase):
    def test_foreign_host_refused(self):
        self.assertEqual(call("/api/state", headers={"Host": "evil.example"})[0], 403)

    def test_a_page_that_is_not_the_studios_own_cannot_mutate(self):
        """The hostile tab: same origin-ish, loopback Host, JSON body, and no token. This is the case the
        Host check and the Origin check both let through when the page is served from 127.0.0.1."""
        code, body = call("/api/jobs", {"kind": "demo"}, headers={"X-Lobiq-Token": ""})
        self.assertEqual(code, 401)
        self.assertIn("capability token", body["error"])
        code, _ = call("/api/jobs", {"kind": "demo"}, headers={"X-Lobiq-Token": "not-the-token"})
        self.assertEqual(code, 401)
        # And the kill switch, which is the one call that can stop a live run.
        self.assertEqual(call("/api/kill", {"run": "nope"}, headers={"X-Lobiq-Token": ""})[0], 401)

    def test_the_token_is_in_the_page_and_nowhere_else(self):
        code, page = call("/", raw=True)
        self.assertEqual(code, 200)
        self.assertIn(TOKEN.encode(), page)
        # A GET endpoint would hand it to any page that can reach the port.
        self.assertEqual(call("/api/token", raw=True)[0], 404)

    def test_cross_origin_post_refused(self):
        code, _ = call("/api/jobs", {"kind": "replay", "day": "S010125"}, headers={"Origin": "http://evil.example"})
        self.assertEqual(code, 403)

    def test_form_post_refused(self):
        code, _ = call("/api/jobs", {"kind": "demo"}, headers={"Content-Type": "text/plain"})
        self.assertEqual(code, 415)

    def test_arguments_validated(self):
        for spec in ({"kind": "backtest", "day": "S010125", "symbols": "QRSIM;id", "strategy": "naive"},
                     {"kind": "backtest", "day": "S010125", "symbols": "QRSIM", "strategy": "naive", "params": ["--report=/etc"]},
                     {"kind": "replay", "day": "../../etc"}, {"kind": "rm"}):
            self.assertEqual(call("/api/jobs", spec)[0], 400, spec)

    def test_no_path_traversal(self):
        self.assertEqual(call("/files/reports/../../../etc/passwd", raw=True)[0], 404)
        self.assertEqual(call("/files/nope/x", raw=True)[0], 404)

    def test_a_chain_name_cannot_leave_the_options_directory(self):
        for chain in ("../../etc/passwd.csv", "/etc/passwd.csv", "..\\..\\passwd.csv"):
            self.assertEqual(call("/api/jobs", {"kind": "surface", "chain": chain, "rate": "0.04"})[0], 400, chain)

    def test_a_symlink_out_of_the_options_directory_is_refused(self):
        """The pattern cannot see a symlink: only resolving the path can."""
        outside = os.path.join(TMP, "outside.csv")
        with open(outside, "w") as f:
            f.write("expiry_years,strike,type,bid,ask\n1,100,C,1,1\n")
        chains = os.path.join(server.DATA, "options")
        os.makedirs(chains, exist_ok=True)
        link = os.path.join(chains, "escape.csv")
        if os.path.lexists(link):
            os.remove(link)
        try:
            os.symlink(outside, link)
        except (OSError, NotImplementedError):
            self.skipTest("no symlinks on this platform")
        try:
            code, body = call("/api/jobs", {"kind": "surface", "chain": "escape.csv", "rate": "0.04"})
            self.assertEqual(code, 400)
            self.assertIn("outside", body["error"])
        finally:
            os.remove(link)

    def test_an_alpha_model_cannot_leave_the_models_directory(self):
        for name in ("alpha:..", "alpha:/etc/passwd", "alpha:..\\x.shape"):
            self.assertEqual(call("/api/jobs", {"kind": "backtest", "day": "S010125", "symbols": "QRSIM", "strategy": name})[0], 400, name)

    def test_names_come_from_the_catalog(self):
        """A strategy or quoter the catalog does not list is refused before a process starts."""
        code, body = call("/api/jobs", {"kind": "backtest", "day": "S010125", "symbols": "QRSIM", "strategy": "nonsense"})
        self.assertEqual(code, 400)
        self.assertIn("unknown strategy", body["error"])
        self.assertEqual(call("/api/jobs", {"kind": "paper", "recording": "sample", "quoter": "nonsense"})[0], 400)
        # And every name the catalog offers is accepted by the pattern that guards it.
        for e in server.catalog()["strategies"]:
            name = e["name"]
            if name.endswith(":"):
                continue  # a family: alpha:<file>, dp:<file>, ext:<file>
            self.assertTrue(server.PATTERNS["strategy"].match(name), name)
        for e in server.catalog()["quoters"]:
            self.assertTrue(server.PATTERNS["quoter"].match(e["name"]), e["name"])

    def test_every_kind_is_a_known_kind(self):
        self.assertEqual(call("/api/jobs", {"kind": "shell"})[0], 400)
        self.assertEqual(call("/api/jobs", {"kind": ""})[0], 400)



class MissingBash(unittest.TestCase):
    """scripts/lobiq is a bash script. Without a shell the studio used to die inside subprocess with a
    FileNotFoundError, which reads as a studio bug; it now says which shell is missing."""

    def setUp(self):
        self.real = server.BASH
        server.BASH = "/nonexistent/bash-for-this-test"

    def tearDown(self):
        server.BASH = self.real

    def test_the_problem_is_named_not_raised(self):
        problem = server.bash_problem()
        self.assertIsNotNone(problem)
        self.assertIn("/nonexistent/bash-for-this-test", problem)

    def test_a_run_is_refused_with_the_reason(self):
        code, body = call("/api/jobs", {"kind": "demo"})
        self.assertEqual(code, 503)
        self.assertIn("/nonexistent/bash-for-this-test", body["error"])

    def test_a_working_shell_reports_nothing(self):
        server.BASH = self.real
        self.assertIsNone(server.bash_problem())


class Server(unittest.TestCase):
    def test_ui_served(self):
        code, body = call("/", raw=True)
        self.assertEqual(code, 200)
        self.assertIn(b"LobIQ studio", body)
        self.assertEqual(call("/static/app.js", raw=True)[0], 200)

    def test_state_lists_days_and_runs(self):
        _, s = call("/api/state")
        self.assertEqual(s["days"][0]["day"], "S010125")
        self.assertEqual(s["days"][0]["date"], "2025-01-01")
        self.assertEqual(s["runs"][0]["run"], "20261012T172311")

    def test_catalog_from_the_tools(self):
        _, c = call("/api/catalog")
        names = {e["name"]: e for e in c["strategies"]}
        if not REAL_BIN:
            self.assertEqual(set(names), {"naive", "dp:"})  # what the stub tool lists, nothing more
        self.assertTrue(names["naive"]["available"])
        self.assertEqual(names["naive"]["keys"], {"size": 100, "max_inventory": 500})
        self.assertEqual({q["name"] for q in c["quoters"]}, {"logit_as", "skew"})
        self.assertTrue(c["venues"])
        self.assertEqual(c["recordings"][0]["id"], "sample")

    def test_catalog_before_a_build(self):
        bin_dir, cache = server.bin_dir, dict(server._TOOL_LISTS)
        server.bin_dir, server._TOOL_LISTS = (lambda: None), {}
        try:
            c = server.catalog()
        finally:
            server.bin_dir, server._TOOL_LISTS = bin_dir, cache
        self.assertIn("microprice", [e["name"] for e in c["strategies"]])
        self.assertFalse(any(e["available"] for e in c["strategies"] + c["quoters"]))

    def test_paper_replay_job(self):
        v = run_job({"kind": "paper", "recording": "sample", "quoter": "skew", "arb": True, "params": ["gamma=0.2"]})
        self.assertEqual(v["rc"], 0, v["lines"])
        self.assertEqual(v["args"][:2], ["paper", "sample"])
        self.assertTrue(v["report"].startswith("/files/reports/paper-"), v)
        rows = call("/api/paper")[1]
        mine = next(r for r in rows if v["report"].endswith(r["name"]))
        self.assertIn("ledger_pnl_usd", mine["summary"])
        if not REAL_BIN:
            _, html = call(v["report"] + "/report.html", raw=True)
            self.assertIn(b"--quoter skew --set arb=1 --set gamma=0.2", html)

    def test_live_and_paper_arguments(self):
        self.assertEqual(server.lobiq_args({"kind": "live", "minutes": "5", "quoter": "skew", "arb": True}),
                         ["live", "5", "--quoter", "skew", "--set", "arb=1"])
        self.assertEqual(server.lobiq_args({"kind": "paper", "recording": "20261012T172311"}), ["paper", "20261012T172311"])
        for bad in ({"kind": "paper", "recording": "../x"}, {"kind": "paper", "recording": "sample", "quoter": "skew;id"},
                    {"kind": "live", "minutes": "5", "params": ["--run=/tmp"]}):
            with self.assertRaises(server.BadRequest):
                server.lobiq_args(bad)

    def test_model_arguments(self):
        self.assertEqual(server.lobiq_args({"kind": "vol", "train": "S010125", "test": "2025-01-02", "symbols": "QRSIM"}),
                         ["vol", "S010125", "2025-01-02", "QRSIM"])
        self.assertEqual(server.lobiq_args({"kind": "alpha", "train": "S010125", "test": "S010225", "symbols": "20"}),
                         ["alpha", "S010125", "S010225", "20", "--model", server.MODELS])
        self.assertEqual(server.lobiq_args({"kind": "alpha", "train": "S010125", "test": "S010225", "horizon": "10", "generations": "30"}),
                         ["alpha", "S010125", "S010225", "--horizon", "10", "--symbolic", "30", "--model", server.MODELS])
        self.assertEqual(server.lobiq_args({"kind": "hawkes", "train": "S010125", "test": "S010225", "window": "5"}),
                         ["hawkes", "S010125", "S010225", "--window", "5"])
        self.assertEqual(server.lobiq_args({"kind": "surface", "chain": "sample", "rate": "0.04"}),
                         ["options", "surface", server.SAMPLE_CHAIN, "--rate", "0.04", "--greeks"])
        self.assertEqual(server.lobiq_args({"kind": "surface", "chain": "spx.csv", "rate": "0.04"})[2], os.path.join(server.CHAINS, "spx.csv"))
        # alpha:NAME is a model the alpha tool saved; the browser never names a path.
        self.assertEqual(server.lobiq_args({"kind": "backtest", "day": "S010125", "symbols": "QRSIM", "strategy": "alpha:QRSIM.alpha"})[3],
                         "alpha:" + os.path.join(server.MODELS, "QRSIM.alpha"))
        self.assertEqual(server.lobiq_args({"kind": "regime", "train": "S010125", "test": "S010225"}), ["regime", "S010125", "S010225"])
        self.assertEqual(server.lobiq_args({"kind": "options", "right": "put", "spot": "100", "strike": "105", "years": "0.5",
                                          "rate": "-0.01", "yield": "0", "vol": ".2"}),
                         ["options", "price", "put", "100", "105", "0.5", "-0.01", "0", ".2"])
        for bad in ({"kind": "hawkes", "train": "S010125", "test": "S010225", "symbols": "--window"},
                    {"kind": "options", "right": "call", "spot": "1e", "strike": "1", "years": "1", "rate": "0", "yield": "0", "vol": "1"},
                    {"kind": "options", "right": "straddle", "spot": "1", "strike": "1", "years": "1", "rate": "0", "yield": "0", "vol": "1"},
                    {"kind": "surface", "chain": "../etc/passwd.csv", "rate": "0"}, {"kind": "surface", "chain": "a/b.csv", "rate": "0"},
                    {"kind": "vol", "train": "S010125", "test": "S010225", "interval": "7"},
                    {"kind": "regime", "train": "S010125", "test": "S010225", "states": "9"},
                    {"kind": "backtest", "day": "S010125", "symbols": "QRSIM", "strategy": "alpha:../x"}):
            with self.assertRaises(server.BadRequest):
                server.lobiq_args(bad)

    def test_option_price_job(self):
        v = run_job({"kind": "options", "right": "call", "spot": "42", "strike": "40", "years": "0.5", "rate": "0.1",
                     "yield": "0", "vol": "0.2"})
        self.assertEqual(v["rc"], 0, v["lines"])
        self.assertTrue(any(l.startswith("| Black-Scholes | 4.7594") for l in v["lines"]), v["lines"])

    def test_backtest_job_to_leaderboard(self):
        v = run_job({"kind": "backtest", "day": "2025-01-01", "symbols": "QRSIM", "strategy": "naive",
                     "params": ["maker_rebate=2000", "taker_fee=3000", "market_data_ns=50000", "order_entry_ns=20000"]})
        self.assertEqual(v["rc"], 0, v["lines"])
        self.assertTrue(v["report"].startswith("/files/reports/backtest-"), v)
        _, html = call(v["report"] + "/report.html", raw=True)
        self.assertIn(b"Backtest: naive", html)
        _, rows = call("/api/leaderboard")
        row = next(r for r in rows if r["path"] == v["report"])
        self.assertEqual(row["strategy"], "naive")
        self.assertIn("dsr", row)
        _, d = call("/api/report?path=" + v["report"])
        self.assertTrue(d["curve"])
        self.assertLessEqual(d["pnl_ci_low"], d["pnl_ci_high"])
        if REAL_BIN:
            self.assertEqual(row["summary"]["total_usd"], "5610.80")
        else:
            self.assertEqual(d["max_drawdown_usd"], 15)
            self.assertEqual(d["maker_share"], 0.75)

    def test_book(self):
        code, b = call("/api/book?day=S010125&symbol=QRSIM&time=10:00:00&levels=3")
        self.assertEqual(code, 200, b)
        self.assertTrue(b["header"].startswith("QRSIM at 10:00:00"))
        self.assertTrue(b["asks"] and b["bids"])
        self.assertLess(b["bids"][0]["price"], b["asks"][0]["price"])
        self.assertEqual(call("/api/book?day=S010125&symbol=QRSIM&time=noon")[0], 400)

    def test_markov(self):
        code, m = call("/api/markov?day=S010125&symbol=QRSIM&buckets=2")
        self.assertEqual(code, 200, m)
        self.assertEqual(len(m["states"]), m["buckets"] * m["max_spread"])
        self.assertTrue(0 <= m["test"]["hit_rate"] <= 1)
        if not REAL_BIN:
            self.assertTrue(m["args"].endswith("QRSIM --json --buckets 2"), m["args"])
        self.assertEqual(call("/api/markov?day=S010125&symbol=QRSIM&buckets=99")[0], 400)

    def test_stream(self):
        code, job = call("/api/jobs", {"kind": "surveil", "day": "S010125"})
        self.assertEqual(code, 201)
        _, body = call(f"/api/jobs/{job['id']}/stream", raw=True)
        self.assertIn(b"event: line", body)
        self.assertIn(b"event: done", body)

    def test_kill_switch_file(self):
        self.assertEqual(call("/api/kill", {"run": "20261012T172311"})[0], 200)
        self.assertTrue(os.path.exists(DATA + "/live/20261012T172311/KILL"))
        self.assertEqual(call("/api/kill", {"run": "../x"})[0], 400)

class Lifecycle(unittest.TestCase):
    """What happens to the processes the studio starts: who stops them, and what the limit is.

    Every case runs `lobiq surveil` against a stub that never returns on its own, so a run that has
    stopped was stopped. The promise under test is the process group: scripts/lobiq execs the tool, so
    killing bash alone would leave the tool writing into a pipe nobody reads.
    """

    def setUp(self):
        self.saved = os.environ.get("LOBIQ_BIN")
        os.environ["LOBIQ_BIN"] = SLOW

    def tearDown(self):
        if self.saved is None:
            os.environ.pop("LOBIQ_BIN", None)
        else:
            os.environ["LOBIQ_BIN"] = self.saved
        server.stop_all("test cleanup")

    def start(self):
        code, job = call("/api/jobs", {"kind": "demo"})
        self.assertEqual(code, 201, job)
        time.sleep(0.5)
        self.assertIsNone(server.JOBS[job["id"]].rc, "the stub exited before the test could stop it")
        return job["id"]

    def wait_stopped(self, jid, seconds=20):
        end = time.time() + seconds
        while time.time() < end and server.JOBS[jid].rc is None:
            time.sleep(0.1)
        return call(f"/api/jobs/{jid}")[1]

    def test_a_reader_that_goes_away_takes_the_run_with_it(self):
        jid = self.start()
        stream = urllib.request.urlopen(BASE + f"/api/jobs/{jid}/stream", timeout=30)
        stream.readline()  # one event, then hang up the way a closing tab does
        stream.close()
        left_at = time.time()
        v = self.wait_stopped(jid)
        self.assertFalse(v["running"], "the run outlived its reader")
        # And promptly: a run noticed only at the next keepalive is a run whose reader left a quarter
        # of a minute ago. This bound is what turned a real flake into a red test.
        self.assertLess(time.time() - left_at, 5.0, "the run took the keepalive's time to notice")
        self.assertEqual(v["stopped"], "the reader disconnected")
        self.assertIn("stopped: the reader disconnected", "\n".join(v["lines"]))

    def test_a_cancel_stops_the_run_and_says_who_stopped_it(self):
        jid = self.start()
        self.assertEqual(call(f"/api/jobs/{jid}/cancel", {})[0], 200)
        v = self.wait_stopped(jid)
        self.assertFalse(v["running"])
        self.assertEqual(v["stopped"], "cancelled")

    def test_one_run_too_many_is_429_with_a_reason(self):
        """A studio with its runs full is not broken, it is full, and it says so."""
        saved = server.MAX_RUNNING
        server.MAX_RUNNING = 1
        try:
            self.start()
            code, body = call("/api/jobs", {"kind": "demo"})
            self.assertEqual(code, 429)
            self.assertIn("limit is 1", body["error"])
        finally:
            server.MAX_RUNNING = saved

    def test_a_run_longer_than_the_clock_is_stopped_by_it(self):
        saved = server.MAX_RUNTIME_S
        server.MAX_RUNTIME_S = 1
        try:
            jid = self.start()
            v = self.wait_stopped(jid)
            self.assertFalse(v["running"])
            self.assertEqual(v["stopped"], "ran longer than 1 s")
        finally:
            server.MAX_RUNTIME_S = saved

    def test_stopping_the_server_stops_what_it_started(self):
        jid = self.start()
        self.assertGreaterEqual(server.stop_all("studio stopped"), 1)
        v = self.wait_stopped(jid)
        self.assertFalse(v["running"])
        self.assertEqual(v["stopped"], "studio stopped")


class Restart(unittest.TestCase):
    """The queue outlives the process: finished runs are written to an index under LOBIQ_DATA, and a
    fresh import lists them with running false, the same ids, ids that only go up, and reports that
    still open. A corrupt index is renamed and the server starts anyway."""

    FRESH = r'''
import json, sys, threading, time, urllib.request
sys.path.insert(0, {here!r})
import server
srv = server.ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
threading.Thread(target=srv.serve_forever, daemon=True).start()
base = "http://127.0.0.1:%d" % srv.server_address[1]
with urllib.request.urlopen(base + "/api/state", timeout=10) as r:
    jobs = {{str(j["id"]): j for j in json.loads(r.read())["jobs"]}}
next_id = server.NEXT_ID[0]
opened = {{}}
for k, v in jobs.items():
    if v.get("report"):
        try:
            with urllib.request.urlopen(base + v["report"] + "/report.html", timeout=10) as r:
                opened[k] = r.status
        except Exception as e:
            opened[k] = str(e)
srv.shutdown()
job = server.start_job({{"kind": "surveil", "day": "S010125"}})
end = time.time() + 60
while job.rc is None and time.time() < end:
    time.sleep(0.05)
print(json.dumps({{"jobs": jobs, "next": next_id, "new_id": job.id, "new_rc": job.rc,
                  "new_lines": job.lines[:6],
                  "opened": opened, "index": server.INDEX}}))
'''

    CORRUPT = r'''
import json, os, sys
sys.path.insert(0, {here!r})
import server
print(json.dumps({{"jobs": len(server.JOBS), "renamed": os.path.isfile(server.INDEX + ".corrupt"),
                  "index": os.path.isfile(server.INDEX)}}))
'''

    def setUp(self):
        self.saved = os.environ.get("LOBIQ_BIN")
        os.makedirs(QUEUE_REPORT, exist_ok=True)
        with open(QUEUE_REPORT + "/report.html", "w") as f:
            f.write("<title>queue test report</title>")
        os.makedirs(QUEUE, exist_ok=True)
        p = QUEUE + "/itch_surveil"
        with open(p, "w", newline="\n") as f:
            # /bin/bash directly. With /usr/bin/env the env hop leaves a bash grandchild outside the
            # tree taskkill walks on Windows, so a cancelled run reports and then never finishes.
            f.write("#!/bin/bash\n"
                    'echo "report: ' + QUEUE_REPORT + '/report.html" >&2\n'
                    'for i in $(seq 1 600); do echo "tick $i"; sleep 0.1; done\n')
        os.chmod(p, os.stat(p).st_mode | stat.S_IEXEC)
        os.environ["LOBIQ_BIN"] = QUEUE

    def tearDown(self):
        server.stop_all("test cleanup")
        if self.saved is None:
            os.environ.pop("LOBIQ_BIN", None)
        else:
            os.environ["LOBIQ_BIN"] = self.saved

    def wait_done(self, jid, seconds=30):
        end = time.time() + seconds
        while time.time() < end:
            v = call(f"/api/jobs/{jid}")[1]
            if not v["running"]:
                return v
            time.sleep(0.1)
        self.fail(f"job {jid} did not finish")

    def fresh(self, code):
        # The same tools a normal run uses: under ctest the suite is given the build's bin directory and
        # the stub set is never written, so forcing STUB here would start the run against an empty one.
        env = dict(os.environ, LOBIQ_BIN=SUITE_BIN)
        r = subprocess.run([sys.executable, "-c", code], env=env, capture_output=True, text=True, timeout=180)
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])
        lines = [l for l in r.stdout.splitlines() if l.startswith("{")]
        self.assertTrue(lines, r.stdout[-2000:])
        return json.loads(lines[-1])

    def test_queue_survives_a_restart(self):
        code, a = call("/api/jobs", {"kind": "surveil", "day": "S010125"})
        self.assertEqual(code, 201, a)
        code, b = call("/api/jobs", {"kind": "surveil", "day": "S010125"})
        self.assertEqual(code, 201, b)
        ids = [a["id"], b["id"]]
        self.assertNotEqual(ids[0], ids[1])
        # Start several and watch them: both in the queue at once, both with output already.
        end = time.time() + 30
        while time.time() < end:
            _, st = call("/api/state")
            views = {j["id"]: j for j in st["jobs"]}
            if all(views.get(i) and views[i]["running"] and views[i]["line_count"] > 0 for i in ids):
                break
            time.sleep(0.1)
        else:
            self.fail("two runs were not both visible with progress in the queue")
        self.assertEqual(views[ids[0]]["args"], a["args"])

        # One is cancelled and says who stopped it.
        self.assertEqual(call(f"/api/jobs/{ids[0]}/cancel", {})[0], 200)
        v = self.wait_done(ids[0])
        self.assertEqual(v["stopped"], "cancelled")
        self.assertIn("stopped: cancelled", "\n".join(v["lines"]))

        # The other ends too, so the index holds two finished records.
        self.assertEqual(call(f"/api/jobs/{ids[1]}/cancel", {})[0], 200)
        self.wait_done(ids[1])
        end = time.time() + 30
        while time.time() < end:
            try:
                with open(server.INDEX, encoding="utf-8") as f:
                    recs = {r["id"]: r for r in json.load(f)}
            except (OSError, ValueError):
                recs = {}
            if all(i in recs for i in ids):
                break
            time.sleep(0.1)
        else:
            self.fail("the finished runs were not written to the index")
        for i in ids:
            r = recs[i]
            self.assertEqual(r["stopped"], "cancelled")
            self.assertIsNotNone(r["rc"])
            self.assertTrue(0 < len(r["lines"]) <= server.INDEX_TAIL)
            self.assertEqual(r["report"], QUEUE_REPORT)
            self.assertEqual(r["spec"]["kind"], "surveil")
        self.assertEqual(server.rel(recs[ids[0]]["report"]), "/files/reports/paper-queue")

        # A fresh process: same ids, finished, reports still open, next id above the maximum restored.
        seen = self.fresh(self.FRESH.format(here=HERE))
        for i in ids:
            self.assertIn(str(i), seen["jobs"])
            v = seen["jobs"][str(i)]
            self.assertFalse(v["running"])
            self.assertEqual(v["stopped"], "cancelled")
            self.assertEqual(v["args"], recs[i]["args"])
            self.assertEqual(v["report"], "/files/reports/paper-queue")
        # The index is shared with the earlier cases in this process, so only these two ids are this
        # test's to pin: a restored record has to list the run and open the report it names.
        self.assertEqual({k: v for k, v in seen["opened"].items() if k in {str(i) for i in ids}},
                         {str(i): 200 for i in ids})
        top = max(int(k) for k in seen["jobs"])
        self.assertEqual(seen["next"], top + 1)
        self.assertGreater(seen["new_id"], max(ids))
        self.assertEqual(seen["new_rc"], 0, seen.get("new_lines"))

        # A corrupt index is renamed once, and the server still starts.
        with open(server.INDEX, "w", encoding="utf-8") as f:
            f.write("{{{ not an index")
        bad = self.fresh(self.CORRUPT.format(here=HERE))
        self.assertEqual(bad["jobs"], 0)
        self.assertTrue(bad["renamed"])
        self.assertFalse(bad["index"])

        print("queue durability ok: 2 runs with progress, 1 cancelled, 2 indexed, "
              "restart kept both ids and reports, next id higher, corrupt index renamed")


class Snapshot(unittest.TestCase):
    def test_static_copy(self):
        out = TMP + "/snap"
        run = out + "/backtest/naive"
        os.makedirs(run)
        with open(run + "/summary.csv", "w") as f:
            f.write("key,value\ntotal_usd,12.50\nfills,3\n")
        with open(run + "/pnl_minutes.csv", "w") as f:
            f.write("minute,total_usd\n0,5\n1,2\n2,12.5\n")
        with open(run + "/report.html", "w") as f:
            f.write("<title>Backtest: naive on QRSIM</title>")
        os.makedirs(out + "/paper")
        with open(out + "/paper/summary.csv", "w") as f:  # a paper-execution report: not a backtest
            f.write('key,value\nledger_pnl_usd,"1.0"\n')
        subprocess.run([sys.executable, os.path.join(HERE, "server.py"), "--snapshot", out], check=True, capture_output=True)
        with open(out + "/studio/index.html") as f:
            self.assertIn('name="lobiq-snapshot"', f.read())
        self.assertTrue(os.path.isfile(out + "/studio/static/app.js"))
        with open(out + "/studio/snapshot.json") as f:
            snap = json.load(f)
        [row] = snap["leaderboard"]
        self.assertEqual((row["path"], row["strategy"], row["max_drawdown_usd"]), ("../backtest/naive", "naive", 3))
        self.assertIn("pnl_ci_low", row)
        self.assertNotIn("demo", snap)

    # --demo runs every tool once on the stored days, so the published page shows results, not refusals.
    def test_demo_results(self):
        out = TMP + "/snapdemo"
        os.makedirs(out)
        subprocess.run([sys.executable, os.path.join(HERE, "server.py"), "--snapshot", out, "--demo"], check=True, capture_output=True)
        with open(out + "/studio/snapshot.json") as f:
            snap = json.load(f)
        demo = snap["demo"]
        day = demo["days"][0]["day"]
        self.assertEqual(snap["state"]["days"], demo["days"])
        self.assertEqual(len(demo["book"]), server.BOOK_SECONDS)
        self.assertIn(f"{day}|QRSIM|10:01:59|10", demo["book"])
        self.assertIn(f"{day}|QRSIM|5", demo["markov"])
        for kind in ("surveil", "vol", "hawkes", "regime", "alpha", "options", "surface"):
            self.assertTrue(demo["analysis"][kind]["command"].startswith("lobiq "), kind)
        self.assertEqual(demo["analysis"]["surface"]["command"], "lobiq options surface data/sample/options_chain.csv --rate 0.04 --greeks")
        self.assertIn("Black-Scholes", demo["analysis"]["options"]["text"])  # the stub prices it


@unittest.skipUnless(REAL_BIN, "needs built tools")
class EndToEnd(unittest.TestCase):
    def test_sweep_is_deflated(self):
        v = run_job({"kind": "backtest", "day": "S010125", "symbols": "QRSIM", "strategy": "imbalance",
                     "params": ["maker_rebate=2000", "taker_fee=3000", "market_data_ns=50000", "order_entry_ns=20000"],
                     "sweeps": ["threshold=0.2,0.4,0.6,0.8,1", "size=100,200"]})
        self.assertEqual(v["rc"], 0, v["lines"])
        _, rows = call("/api/leaderboard")
        sweep = [r for r in rows if r["group"] == v["report"]]
        self.assertEqual(len(sweep), 10)
        self.assertEqual(max(float(r["summary"]["total_usd"]) for r in sweep), 8551.50)
        self.assertTrue(all(r["trials"] == 10 for r in sweep))
        self.assertTrue(all(r["dsr"] is None or r["dsr"] <= r["psr"] + 1e-12 for r in sweep))
        # The backend (src/backtest/metrics.hpp) writes the same statistics into summary.csv.
        for r in sweep:
            s = r["summary"]
            self.assertEqual(int(s["trials"]), 10)
            self.assertAlmostEqual(float(s["sharpe_minute"]), r["sharpe_minute"], places=5)
            self.assertAlmostEqual(float(s["psr"]), r["psr"], places=5)
            self.assertAlmostEqual(float(s["dsr"]), r["dsr"], places=5)
            self.assertAlmostEqual(float(s["max_drawdown_usd"]), r["max_drawdown_usd"], places=2)

    def test_catalog_matches_the_tools(self):
        with open(os.path.join(HERE, "catalog.json")) as f:
            cat = json.load(f)
        for kind in ("strategies", "quoters"):
            built = {e["name"] for e in server.tool_list(kind)}
            self.assertEqual({e["name"] for e in cat[kind]}, built, kind)

    def test_paper_replay_is_the_demo(self):
        v = run_job({"kind": "paper", "recording": "sample", "arb": True})
        self.assertEqual(v["rc"], 0, v["lines"][-5:])
        rows = call("/api/paper")[1]
        mine = next(r for r in rows if v["report"].endswith(r["name"]))
        self.assertEqual(mine["summary"]["decision_hash_v2"], "510bf844d3995b0b")  # scripts/demo/paper.sh

    def test_markov_predicts_the_afternoon(self):
        _, m = call("/api/markov?day=S010125&symbol=QRSIM")
        self.assertGreater(m["test"]["moves"], 100)
        self.assertAlmostEqual(sum(st["time_share"] for st in m["states"]), 1, places=4)
        self.assertTrue(m["transitions"])

    def test_replay_job(self):
        v = run_job({"kind": "replay", "day": "S010125"})
        self.assertEqual(v["rc"], 0, v["lines"])
        self.assertIn("0 check failures", v["lines"][-1])


if __name__ == "__main__":
    try:
        unittest.main(verbosity=2)
    finally:
        SRV.shutdown()
        shutil.rmtree(TMP, ignore_errors=True)
