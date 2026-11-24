"""lobiq studio: a local web UI over the lobiq command. Standard library only.

It runs scripts/lobiq as jobs (argument lists, never a shell), streams their output, and reads the
stores, live runs and reports on disk. Only loopback Host names are answered, and state-changing
requests must be same-origin JSON, so other web pages cannot drive it. A same-origin-ish page that
can still address 127.0.0.1 (a hostile tab, a proxied preview) is stopped by a capability token: one
random value per process, delivered only in the page the server itself renders, required on every
mutation.
"""

import argparse
import hashlib
import html
import hmac
import io
import json
import os
import re
import secrets
import select
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.parse
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import metrics  # noqa: E402
import render  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
STATIC = os.path.join(HERE, "static")
LOBIQ = os.path.join(ROOT, "scripts", "lobiq")
DATA = os.environ.get("LOBIQ_DATA") or os.path.join(os.path.expanduser("~"), "data")
REPORTS = os.environ.get("LOBIQ_REPORTS") or os.path.join(DATA, "reports")
OUT = os.path.join(ROOT, "out")
RESULTS = os.path.join(ROOT, "docs", "results")
TREES = {"reports": REPORTS, "out": OUT, "live": os.path.join(DATA, "live")}
LOOPBACK = {"127.0.0.1", "localhost", "[::1]"}

# One capability token per process. It is not a secret from the person at the keyboard — the page the
# server renders carries it — it is a secret from every other page in the browser, which cannot read a
# response it did not get cross-origin permission for. Minted with `secrets`, so it is not guessable
# and not stable across restarts: a stale tab gets 401 and has to reload.
TOKEN = secrets.token_urlsafe(32)
TOKEN_META = '<meta name="lobiq-token" content="{}">'

DAY = r"(?:S\d{6}|\d{4}-\d{2}-\d{2})"
SYM = r"[A-Z0-9.]{1,8}"
PATTERNS = {
    "day": re.compile(rf"^{DAY}$"),
    "days": re.compile(rf"^{DAY}(?:,{DAY})*$"),
    "symbols": re.compile(rf"^{SYM}(?:,{SYM})*$"),
    "symbol": re.compile(rf"^{SYM}$"),
    "strategy": re.compile(r"^[a-z_][a-z0-9_]*(?::[A-Za-z0-9_][A-Za-z0-9_.-]*)?$"),
    "param": re.compile(r"^[a-z_][a-z0-9_]*=[0-9eE.+\-]+$"),
    "sweep": re.compile(r"^[a-z_][a-z0-9_]*=[0-9eE.+\-]+(?:,[0-9eE.+\-]+)*$"),
    "pairs": re.compile(rf"^{SYM}:{SYM}(?::-1)?(?:,{SYM}:{SYM}(?::-1)?)*$"),
    "run": re.compile(r"^\d{8}T\d{6}$"),
    "time": re.compile(r"^\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?$"),
    "minutes": re.compile(r"^[1-9]\d{0,3}$"),
    "levels": re.compile(r"^[1-9]\d?$"),
    "recording": re.compile(r"^(?:sample|\d{8}T\d{6})$"),
    "quoter": re.compile(r"^[a-z_][a-z0-9_]*$"),
    "buckets": re.compile(r"^(?:[2-9]|1[0-9]|20)$"),
    "universe": re.compile(rf"^(?:[1-9]\d?|{SYM}(?:,{SYM})*)$"),
    "number": re.compile(r"^-?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$"),
    "right": re.compile(r"^(?:call|put)$"),
    "chain": re.compile(r"^(?:sample|[A-Za-z0-9_-][A-Za-z0-9_.-]*\.csv)$"),
    "horizon": re.compile(r"^(?:[1-9]\d{0,2})$"),
    "generations": re.compile(r"^(?:[1-9]\d{0,2})$"),
    "interval": re.compile(r"^(?:1|2|3|4|5|6|10|12|15|20|30|60)$"),
    "window": re.compile(r"^(?:[1-9]|[1-5]\d|60)$"),
    "states": re.compile(r"^[2-6]$"),
}
SAMPLE = os.path.join(ROOT, "data", "sample", "pm-20261009T1600-20min")
SAMPLE_CHAIN = os.path.join(ROOT, "data", "sample", "options_chain.csv")
CHAINS = os.path.join(DATA, "options")  # option chains the studio may read: DATA/options/*.csv
MODELS = os.path.join(REPORTS, "alpha-models")
# Finished runs, so the queue a restarted server lists is the queue it had. A cache: nothing here is
# required to start, and the report a record points at is only offered while the file still exists.
INDEX = os.path.join(DATA, "studio-jobs.json")
INDEX_TAIL = 40  # output lines kept per run; the whole log is in the report on disk
# Saved parameter sets: user data, not a cache, so a failed write is reported rather than dropped.
PARAMS_FILE = os.path.join(DATA, "studio-params.json")
PARAM_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$")


class BadRequest(Exception):
    pass


class Conflict(Exception):
    """A name already saved, and no overwrite was asked for."""


class StoreError(Exception):
    """The parameter store could not be written; user data, so the page is told."""


class BundleRefused(Exception):
    """A run cannot be exported: still running, no report, or report files gone. Carries the status."""

    def __init__(self, status, message):
        super().__init__(message)
        self.status, self.message = status, message


def field(spec, name, kind, required=True):
    v = spec.get(name)
    if v in (None, "", []):
        if required:
            raise BadRequest(f"{name} is required")
        return None
    if not isinstance(v, str) or not PATTERNS[kind].match(v):
        raise BadRequest(f"bad {name}: {v!r}")
    return v


def param_name(v):
    """A set name doubles as its id in the URL, so it stays short and free of slashes and markup."""
    if not isinstance(v, str):
        raise BadRequest("name is required")
    v = v.strip()
    if not PARAM_NAME.match(v):
        raise BadRequest("bad name: 1-64 letters, digits, spaces, dot, underscore or dash, starting with a letter or digit")
    return v


def inside(base, name, what):
    """A file name that must land inside `base`, or BadRequest. Three ways to leave a directory, and the
    name pattern alone stops only the first: `..` components, an absolute path, and a symlink that a
    file inside the directory points through. The realpath test covers all three."""
    if not name or os.path.isabs(name) or ".." in name.replace("\\", "/").split("/"):
        raise BadRequest(f"bad {what}: {name!r} leaves its directory")
    b = os.path.realpath(base)
    p = os.path.realpath(os.path.join(b, name))
    if not p.startswith(b + os.sep):
        raise BadRequest(f"bad {what}: {name!r} resolves outside {os.path.basename(base)}")
    return p


def names_in_catalog(kind):
    """The names the catalog offers for a strategy or quoter, read from the file every start, so a name
    the tools do not have is refused here instead of dying inside the tool with a usage error."""
    with open(os.path.join(HERE, "catalog.json"), encoding="utf-8") as f:
        return {e["name"] for e in json.load(f)[kind]}


def enum(name, value, kind):
    """A strategy or quoter name must be one the catalog lists. The prefixed families (`alpha:`, `dp:`,
    `ext:`) carry a file name after the colon and are checked by `inside`, so only the bare name is
    compared here."""
    if ":" in value:
        return value
    if value not in names_in_catalog(kind):
        raise BadRequest(f"unknown {name} {value!r}")
    return value


def strings(spec, name, kind):
    vs = spec.get(name) or []
    if not isinstance(vs, list) or len(vs) > 32:
        raise BadRequest(f"bad {name}")
    for v in vs:
        if not isinstance(v, str) or not PATTERNS[kind].match(v):
            raise BadRequest(f"bad {name}: {v!r}")
    return vs


def lobiq_args(spec):
    """Validated job spec -> arguments to scripts/lobiq. Every value matches a fixed pattern."""
    kind = spec.get("kind")
    opt = lambda *xs: [x for x in xs if x]
    if kind == "backtest":
        strategy = enum("strategy", field(spec, "strategy", "strategy"), "strategies")
        if strategy.startswith("alpha:"):  # a model the alpha tool saved, by file name only
            strategy = "alpha:" + inside(MODELS, strategy[len("alpha:"):], "model")
        args = ["backtest", field(spec, "day", "day"), field(spec, "symbols", "symbols"), strategy]
        args += strings(spec, "params", "param")
        for s in strings(spec, "sweeps", "sweep"):
            args += ["--sweep", s]
        return args
    if kind == "replay":
        return ["replay", field(spec, "day", "day")]
    if kind == "realism":
        return ["realism", field(spec, "day", "day"), field(spec, "symbol", "symbol")]
    if kind == "lobster":
        return ["lobster", field(spec, "day", "day"), field(spec, "symbols", "symbols")]
    if kind == "mlofi":
        return ["mlofi", field(spec, "day", "day"), field(spec, "symbols", "symbols")]
    if kind in ("surveil", "bestex"):
        return opt(kind, field(spec, "day", "day"), field(spec, "symbols", "symbols", False))
    if kind == "study":
        return ["study", field(spec, "train", "days"), field(spec, "test", "days")]
    if kind in ("vol", "hawkes", "regime", "alpha"):
        args = opt(kind, field(spec, "train", "days"), field(spec, "test", "days"), field(spec, "symbols", "universe", False))
        # Each tool's own settings; the alpha model always saves its files where alpha: can find them.
        flags = {"vol": [("interval", "--interval")], "hawkes": [("window", "--window")], "regime": [("states", "--states")],
                 "alpha": [("horizon", "--horizon"), ("generations", "--symbolic")]}[kind]
        for name, flag in flags:
            v = field(spec, name, name, False)
            if v:
                args += [flag, v]
        return args + (["--model", MODELS] if kind == "alpha" else [])
    if kind == "surface":
        c = field(spec, "chain", "chain")
        path = SAMPLE_CHAIN if c == "sample" else inside(CHAINS, c, "chain")
        return ["options", "surface", path, "--rate", field(spec, "rate", "number"), "--greeks"]
    if kind == "options":
        return ["options", "price", field(spec, "right", "right"),
                *(field(spec, k, "number") for k in ("spot", "strike", "years", "rate", "yield", "vol"))]
    if kind == "leadlag":
        return opt("leadlag", field(spec, "days", "days"), field(spec, "pairs", "pairs", False))
    if kind == "book":
        return opt("book", field(spec, "day", "day"), field(spec, "symbol", "symbol"), field(spec, "time", "time"),
                   field(spec, "levels", "levels", False))
    if kind == "markov":
        args = ["markov", field(spec, "day", "day"), field(spec, "symbol", "symbol"), "--json"]
        b = field(spec, "buckets", "buckets", False)
        return args + ["--buckets", b] if b else args
    if kind == "get":
        return ["get", *field(spec, "days", "days").split(",")]
    if kind in ("live", "paper"):
        args = ["live", field(spec, "minutes", "minutes")] if kind == "live" else ["paper", field(spec, "recording", "recording")]
        q = field(spec, "quoter", "quoter", False)
        if q:
            args += ["--quoter", enum("quoter", q, "quoters")]
        if spec.get("arb") is True:
            args += ["--set", "arb=1"]
        for kv in strings(spec, "params", "param"):
            args += ["--set", kv]
        return args
    if kind == "review":
        return ["review", field(spec, "run", "run")]
    if kind == "demo":
        return ["demo", OUT]
    raise BadRequest(f"unknown kind {kind!r}")


def find_bash():
    # On Windows the first bash on PATH is often the WSL launcher; Git's bash runs the stub tools.
    git = shutil.which("git") if os.name == "nt" else None
    gb = git and os.path.join(os.path.dirname(os.path.dirname(git)), "bin", "bash.exe")
    return gb if gb and os.path.isfile(gb) else shutil.which("bash") or "bash"


BASH = find_bash()


def bash_problem():
    """None if `BASH` can run a script, else one line naming it and what to do about it.

    scripts/lobiq is a bash script, so on Windows the studio needs Git Bash: without it the first run
    dies inside subprocess with a FileNotFoundError, which reads as a studio bug rather than a missing
    prerequisite. On POSIX a missing bash is rarer but the sentence is the same shape.
    """
    try:
        r = subprocess.run([BASH, "-c", "exit 0"], capture_output=True, timeout=30)
    except (OSError, subprocess.SubprocessError) as e:
        return f"cannot run {BASH} ({e}); " + (
            "install Git for Windows, which brings bash.exe, and put it on PATH"
            if os.name == "nt" else "install bash")
    if r.returncode != 0:
        return f"{BASH} exited {r.returncode} on a trivial script; the studio needs a working bash"
    return None


def run_lobiq(args, timeout=None):
    return subprocess.run([BASH, LOBIQ, *args], cwd=ROOT, capture_output=True, text=True,
                          timeout=timeout)


def _group_popen(args):
    """A child in its own process group, so stopping it stops the tool it started.

    scripts/lobiq is a bash script that execs a tool: killing the bash pid leaves the tool running and
    holding the pipe, which is how a cancelled job keeps writing to a console nobody is reading.
    """
    kw = {"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP} if os.name == "nt" else {"start_new_session": True}
    return subprocess.Popen(args, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            stdin=subprocess.DEVNULL, text=True, bufsize=1, **kw)


def kill_group(proc, grace=5.0):
    """SIGTERM the whole group, then SIGKILL what is left after `grace` seconds."""
    if proc.poll() is not None:
        return
    try:
        if os.name == "nt":
            subprocess.run(["taskkill", "/T", "/F", "/PID", str(proc.pid)], capture_output=True, timeout=grace)
            return
        os.killpg(proc.pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError, OSError):
        return
    end = time.time() + grace
    while time.time() < end and proc.poll() is None:
        time.sleep(0.05)
    if proc.poll() is None:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError, OSError):
            pass


class Busy(Exception):
    """More runs than the studio will start at once."""


class ReaderGone(Exception):
    """The stream's reader left; internal to _stream, never seen by a client."""


class Job:
    def __init__(self, jid, spec, args, origin=None):
        self.id, self.spec, self.args = jid, spec, args
        self.origin = origin  # the saved parameter set this run came from, by name, or None
        self.lines, self.rc, self.report = [], None, None
        self.report_files = []  # relative paths of the report directory when the run finished
        self.started, self.ended, self.stop_reason = time.time(), None, None
        self.cond = threading.Condition()
        self.proc = _group_popen([BASH, LOBIQ, *args])
        threading.Thread(target=self._pump, daemon=True).start()

    def terminate(self, reason):
        """Stop the run and say who stopped it: the person, the tab that went away, or the clock."""
        with self.cond:
            if self.rc is not None:
                return
            self.stop_reason = self.stop_reason or reason
            self.lines.append(f"stopped: {self.stop_reason}")
            self.cond.notify_all()
        kill_group(self.proc)

    def _pump(self):
        for line in self.proc.stdout:
            line = line.rstrip("\n")
            m = re.match(r"^report: (.+?)(?:/(?:report|index)\.html)?$", line)
            with self.cond:
                if m:
                    self.report = m.group(1)
                self.lines.append(line)
                self.cond.notify_all()
        rc = self.proc.wait()
        # Walk the report before publishing rc: a record that names files never has rc set without them.
        report = self.report
        files = report_files(report) if report else []
        with self.cond:
            self.report_files = files
            self.rc, self.ended = rc, time.time()
            self.cond.notify_all()
        save_index()

    @classmethod
    def restored(cls, rec):
        """A finished run read back from the index: same view, no process behind it."""
        j = cls.__new__(cls)
        j.id, j.spec, j.args = int(rec["id"]), rec["spec"], rec["args"]
        j.origin = rec.get("origin") if isinstance(rec.get("origin"), str) else None
        j.lines = [str(x) for x in rec.get("lines") or []][-INDEX_TAIL:]
        j.rc, j.report = int(rec["rc"]), rec.get("report")
        j.report_files = [str(x) for x in rec.get("report_files") or []]
        j.started, j.ended = float(rec["started"]), float(rec["ended"])
        j.stop_reason = rec.get("stopped")
        j.cond = threading.Condition()
        j.proc = None
        return j

    def view(self, tail=None):
        with self.cond:
            lines = self.lines if tail is None else self.lines[-tail:]
            return {"id": self.id, "spec": self.spec, "args": self.args, "rc": self.rc, "running": self.rc is None,
                    "stopped": self.stop_reason,
                    "started": self.started, "ended": self.ended, "report": rel(self.report), "lines": list(lines),
                    "line_count": len(self.lines)}


JOBS, JOBS_LOCK, NEXT_ID = {}, threading.Lock(), [1]
MAX_JOBS = 100


def _job_record(job):
    # Read fields without the job's condition: save_index holds JOBS_LOCK and the pump calls it after
    # rc is set, so there is no reader that could see half a record.
    return {"id": job.id, "spec": job.spec, "args": job.args, "rc": job.rc,
            "stopped": job.stop_reason, "started": job.started, "ended": job.ended,
            "report": job.report, "origin": job.origin, "report_files": job.report_files,
            "lines": job.lines[-INDEX_TAIL:]}


def save_index():
    """Finished runs to INDEX. Best effort: a read-only or full data directory must not stop the queue,
    and the write is atomic so a crash mid-save leaves the previous index intact."""
    with JOBS_LOCK:
        recs = [_job_record(j) for j in sorted(JOBS.values(), key=lambda j: j.id) if j.rc is not None][-MAX_JOBS:]
        tmp = INDEX + ".tmp"
        try:
            os.makedirs(os.path.dirname(INDEX), exist_ok=True)
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(recs, f)
            os.replace(tmp, INDEX)
        except OSError:
            pass


def load_index():
    """Finished runs from the last server. Absent is a first start; corrupt is renamed once and the
    server goes on with an empty queue rather than refusing to start over a cache file."""
    try:
        with open(INDEX, encoding="utf-8") as f:
            recs = json.load(f)
        if not isinstance(recs, list):
            raise ValueError("index is not a list of runs")
    except FileNotFoundError:
        return
    except (OSError, ValueError):
        try:
            os.replace(INDEX, INDEX + ".corrupt")
        except OSError:
            pass
        return
    found = {}
    for rec in recs:
        try:
            jid, rc = int(rec["id"]), int(rec["rc"])
            if not isinstance(rec["spec"], dict) or not isinstance(rec["args"], list):
                continue
            report = rec.get("report")
            if not (isinstance(report, str) and os.path.exists(report)):
                report = None  # the tree is gone: the run is still listed, its report is not offered
            found[jid] = Job.restored(dict(rec, id=jid, rc=rc, report=report))
        except (KeyError, TypeError, ValueError, AttributeError):
            continue  # one unreadable record does not cost the whole file
    with JOBS_LOCK:
        for jid in sorted(found)[-MAX_JOBS:]:
            JOBS[jid] = found[jid]
        if JOBS:  # ids only ever go up, so a new run cannot reuse a restored one
            NEXT_ID[0] = max(JOBS) + 1


PARAMS_LOCK = threading.Lock()
PARAMS = []  # set by load_params below, at import


def _param_record(rec):
    """One stored set, or None for a record that cannot be trusted. The saved args are kept verbatim:
    the whole point is that a rerun runs the command that was stored, not today's defaults."""
    try:
        name = param_name(rec["name"])
        spec, args = rec["spec"], rec["args"]
        if not isinstance(spec, dict) or not isinstance(args, list) or not args:
            return None
        if not all(isinstance(a, str) for a in args):
            return None
        created = float(rec["created"])
    except (KeyError, TypeError, ValueError, BadRequest):
        return None
    return {"id": name, "name": name, "spec": spec, "args": list(args), "created": created}


def save_params(recs):
    """The whole store, atomically. Unlike the job index this is user data: a failure is raised so the
    page can say the set was not saved, instead of showing it until the next start."""
    tmp = PARAMS_FILE + ".tmp"
    try:
        os.makedirs(os.path.dirname(PARAMS_FILE), exist_ok=True)
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(recs, f)
        os.replace(tmp, PARAMS_FILE)
    except OSError as e:
        raise StoreError(f"cannot write the parameter store: {e}") from e


def load_params():
    """Saved sets from disk. Absent is a first start; corrupt is renamed once and the studio starts with
    an empty list rather than refusing over a file no page can repair."""
    try:
        with open(PARAMS_FILE, encoding="utf-8") as f:
            recs = json.load(f)
        if not isinstance(recs, list):
            raise ValueError("parameter store is not a list of sets")
    except FileNotFoundError:
        return []
    except (OSError, ValueError):
        try:
            os.replace(PARAMS_FILE, PARAMS_FILE + ".corrupt")
        except OSError:
            pass
        return []
    found, seen = [], set()
    for rec in recs:
        r = _param_record(rec)
        if r is not None and r["name"] not in seen:  # one bad record does not cost the file
            found.append(r)
            seen.add(r["name"])
    return found


def param_sets():
    """The list the page shows: name, exact argv and creation time. The spec stays inside the store."""
    with PARAMS_LOCK:
        recs = sorted(PARAMS, key=lambda r: r["created"], reverse=True)
        return [{"id": r["id"], "name": r["name"], "args": list(r["args"]), "created": r["created"]} for r in recs]


def save_param_set(name, spec, overwrite=False):
    """Validate the spec exactly as a run would, keep the argv that produces, and refuse a taken name
    unless `overwrite` is explicit. Nothing is filled in: what the form sent is what gets stored."""
    name = param_name(name)
    if not isinstance(spec, dict):
        raise BadRequest("spec must be a JSON object")
    args = lobiq_args(spec)
    with PARAMS_LOCK:
        if any(r["name"] == name for r in PARAMS) and overwrite is not True:
            raise Conflict(f"a set named {name!r} already exists; overwrite it to replace it")
        rec = {"id": name, "name": name, "spec": spec, "args": list(args), "created": time.time()}
        kept = [r for r in PARAMS if r["name"] != name] + [rec]
        save_params(kept)
        PARAMS[:] = kept
    return {"id": rec["id"], "name": name, "args": list(args), "created": rec["created"]}


def find_param(pid):
    if not isinstance(pid, str):
        return None
    with PARAMS_LOCK:
        for r in PARAMS:
            if r["id"] == pid:
                return dict(r)
    return None


def delete_param_set(pid):
    with PARAMS_LOCK:
        kept = [r for r in PARAMS if r["id"] != pid]
        if len(kept) == len(PARAMS):
            return False
        save_params(kept)
        PARAMS[:] = kept
    return True


def run_param_set(pid):
    """One click: the stored spec and its stored argv go through start_job, so the index, the stream and
    cancellation behave exactly as for a typed run."""
    rec = find_param(pid)
    return None if rec is None else start_job(rec["spec"], rec["args"], origin=rec["name"])


# What the studio will run at once, and for how long. A local UI is used by one person: four runs is
# room to start a backtest and look at a book while a replay streams, and an hour is longer than any
# tool here takes on a stored day (a real download is the exception, and says so).
MAX_RUNNING = 4
MAX_RUNTIME_S = 3600


def running_jobs():
    return [j for j in list(JOBS.values()) if j.rc is None]


def stop_all(reason="server stopped"):
    """Every running job, for a shutdown or a test of one. Waits for each group to be reaped, so the
    index saved next records these runs as finished instead of losing them with the process."""
    jobs = running_jobs()
    for j in jobs:
        j.terminate(reason)
    end = time.time() + 8
    for j in jobs:
        while j.rc is None and time.time() < end:
            time.sleep(0.05)
    return len(jobs)


def _reap():
    """The clock: a run that outlives MAX_RUNTIME_S is stopped with a line that says so."""
    while True:
        time.sleep(1)
        now = time.time()
        for j in running_jobs():
            if now - j.started > MAX_RUNTIME_S:
                j.terminate(f"ran longer than {int(MAX_RUNTIME_S)} s")


threading.Thread(target=_reap, daemon=True).start()

load_index()  # the finished runs a previous server wrote, listed before the first request
PARAMS = load_params()  # saved sets before the first request; a corrupt file is already renamed


def start_job(spec, args=None, origin=None):
    args = lobiq_args(spec) if args is None else list(args)
    with JOBS_LOCK:
        run = running_jobs()
        if len(run) >= MAX_RUNNING:
            raise Busy(f"{len(run)} runs already going (the limit is {MAX_RUNNING}); wait for one or cancel it")
        jid = NEXT_ID[0]
        NEXT_ID[0] += 1
        JOBS[jid] = Job(jid, spec, args, origin)
        for old in sorted(JOBS)[:-MAX_JOBS]:
            if JOBS[old].rc is not None:
                del JOBS[old]
        return JOBS[jid]


def rel(path):
    """Absolute path inside one of the served trees -> /files/<tree>/<path>, else None."""
    if not path:
        return None
    p = os.path.realpath(path)
    for name, base in TREES.items():
        b = os.path.realpath(base)
        if p == b or p.startswith(b + os.sep):
            return f"/files/{name}/" + os.path.relpath(p, b).replace(os.sep, "/").removeprefix(".")
    return None


def resolve(tree, sub):
    base = TREES.get(tree)
    if base is None:
        return None
    b = os.path.realpath(base)
    p = os.path.realpath(os.path.join(b, urllib.parse.unquote(sub)))
    return p if p == b or p.startswith(b + os.sep) else None


RESULT_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.md$")


def result_names():
    """The markdown result documents, taken from the directory and never from a request."""
    base = os.path.realpath(RESULTS)
    try:
        names = os.listdir(base)
    except OSError:
        return []
    out = []
    for name in names:
        if not RESULT_NAME.match(name):
            continue
        p = os.path.realpath(os.path.join(base, name))
        if (p == base or p.startswith(base + os.sep)) and os.path.isfile(p):
            out.append(name)
    return sorted(out)


def result_path(name):
    """A name in that fixed list -> its path; a bad name is a 400, an absent one None (a 404)."""
    if not isinstance(name, str) or not RESULT_NAME.match(name):
        raise BadRequest("bad result name")
    if name not in result_names():
        return None
    return os.path.realpath(os.path.join(os.path.realpath(RESULTS), name))


def read_result(name):
    path = result_path(name)
    if path is None:
        return None
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def result_docs():
    """The listing for /api/results: name, title and first paragraph of every document."""
    docs = []
    for name in result_names():
        try:
            src = read_result(name)
        except OSError:
            continue
        if src is not None:
            docs.append({"name": name, "title": render.title(src), "summary": render.summary(src)})
    return docs


def du(path):
    total = 0
    for dp, _, fs in os.walk(path):
        for f in fs:
            try:
                total += os.path.getsize(os.path.join(dp, f))
            except OSError:
                pass
    return total


def list_days():
    out = []
    if not os.path.isdir(DATA):
        return out
    for name in sorted(os.listdir(DATA)):
        m = re.match(r"^store-S(\d{2})(\d{2})(\d{2})-v50$", name)
        d = os.path.join(DATA, name)
        if m and os.path.isdir(d):
            syms = sum(1 for f in os.listdir(d) if f.endswith(".idx"))
            out.append({"day": f"S{m[1]}{m[2]}{m[3]}", "date": f"20{m[3]}-{m[1]}-{m[2]}", "symbols": syms, "bytes": du(d)})
    return out


def read_tsv(path):
    try:
        with open(path) as f:
            return dict(line.rstrip("\n").split("\t", 1) for line in f if "\t" in line)
    except OSError:
        return {}


def list_runs():
    base = TREES["live"]
    out = []
    if not os.path.isdir(base):
        return out
    for name in sorted(os.listdir(base), reverse=True):
        d = os.path.join(base, name)
        if not os.path.isdir(d):
            continue
        s = read_tsv(os.path.join(d, "summary.tsv"))
        status = "killed" if os.path.exists(os.path.join(d, "KILL")) else ("done" if s else "running or stopped")
        rep = os.path.join(d, "report", "report.html")
        out.append({"run": name, "status": status, "summary": s, "bytes": du(d),
                    "report": rel(rep) if os.path.isfile(rep) else None})
    return out


def find_reports(limit=500):
    """Backtest report directories (summary.csv) under the served trees, newest first."""
    found = []
    for tree in ("reports", "out"):
        base = TREES[tree]
        if not os.path.isdir(base):
            continue
        for dp, dns, fs in os.walk(base):
            if dp[len(base):].count(os.sep) >= 4:
                dns[:] = []
            if "summary.csv" in fs:
                found.append(dp)
    found.sort(key=lambda d: os.path.getmtime(os.path.join(d, "summary.csv")), reverse=True)
    return found[:limit]


def report_entry(d, bootstrap=False):
    m = metrics.report_metrics(d, bootstrap)
    if m is None:
        return None
    parent = os.path.dirname(d)
    group = parent if os.path.isfile(os.path.join(parent, "index.html")) else d
    m.update(path=rel(d), group=rel(group), label=os.path.basename(d), mtime=os.path.getmtime(os.path.join(d, "summary.csv")))
    return m


def leaderboard():
    """Every report with metrics; one symbol's runs in one sweep are deflated together, as itch_backtest does."""
    groups = {}
    for d in find_reports():
        e = report_entry(d)
        if e:
            groups.setdefault((e["group"], e["symbol"]), []).append(e)
    rows = []
    for runs in groups.values():
        rows += metrics.deflate(runs)
    return rows


# The totals a comparison pins, in the order they are shown. Values stay exactly as summary.csv wrote
# them (strings), so the comparison groups can never rescale or round a number behind the reader's back.
COMPARE_TOTALS = ("total_usd", "fees_usd", "fills", "orders", "cancels", "events", "volume_shares",
                  "max_abs_inventory", "diverted_shares")


def compare_params(spec):
    """A run's parameters from its spec as name/value pairs, or None when no spec was recorded.

    Only what the spec holds appears here: the report directories on disk carry no parameter file, so a
    run restored from one has no parameters rather than the defaults its strategy happens to have today.
    """
    if not isinstance(spec, dict) or not spec:
        return None
    rows = []
    kind = spec.get("kind")
    if isinstance(kind, str) and kind:
        rows.append({"name": "kind", "value": kind})
    for name in sorted(spec):
        if name == "kind":
            continue
        v = spec[name]
        if v in (None, "", []):
            continue
        if isinstance(v, list):
            v = ", ".join(str(x) for x in v)
        elif isinstance(v, bool):
            v = "yes" if v else "no"
        else:
            v = str(v)
        rows.append({"name": name, "value": v})
    return rows


def compare_run(rec):
    """One side of a comparison. A field the run never recorded is null and named in not_recorded;
    nothing here fills an unknown with a zero or a guessed value."""
    spec = rec.get("spec")
    params = compare_params(spec)
    summary = rec.get("summary") if isinstance(rec.get("summary"), dict) else {}
    started, ended = rec.get("started"), rec.get("ended")
    try:
        elapsed = float(ended) - float(started) if started is not None and ended is not None else None
    except (TypeError, ValueError):
        elapsed = None
    if elapsed is not None and elapsed < 0:
        elapsed = None
    try:
        events = int(float(summary["events"])) if summary.get("events") is not None else None
    except (TypeError, ValueError):
        events = None
    throughput, why = None, None
    if elapsed is None:
        why = "elapsed time was not recorded"
    elif elapsed == 0:
        why = "elapsed time was zero"
    elif events is None:
        why = "the report records no event count"
    else:
        throughput = {"events": events, "per_s": events / elapsed}
    totals = {k: summary[k] for k in COMPARE_TOTALS if k in summary}
    not_recorded = {}
    if params is None:
        not_recorded["parameters"] = "no parameter file was recorded for this run"
    if throughput is None:
        not_recorded["throughput"] = why
    if not totals:
        not_recorded["totals"] = "no report summary was found for this run"
    args = rec.get("args")
    return {"id": rec.get("id"), "label": f"run {rec.get('id')}", "parameters": params, "elapsed_s": elapsed,
            "throughput": throughput, "totals": totals, "not_recorded": not_recorded,
            "command": "lobiq " + " ".join(str(a) for a in args) if isinstance(args, list) and args else None}


def compare_payload(a, b):
    """Two runs side by side: each parameter with both values and whether they differ, then the pinned
    totals. Pure over the two records, so a test can drive it without a server."""
    runs = [compare_run(a), compare_run(b)]
    names = []
    for r in runs:
        for p in r["parameters"] or []:
            if p["name"] not in names:
                names.append(p["name"])

    def value(run, name):
        for p in run["parameters"] or []:
            if p["name"] == name:
                return p["value"]
        return None

    params = [{"name": n, "a": value(runs[0], n), "b": value(runs[1], n),
               "differ": value(runs[0], n) != value(runs[1], n)} for n in names]
    keys = [k for k in COMPARE_TOTALS if k in runs[0]["totals"] or k in runs[1]["totals"]]
    totals = [{"name": k, "a": runs[0]["totals"].get(k), "b": runs[1]["totals"].get(k),
               "differ": runs[0]["totals"].get(k) != runs[1]["totals"].get(k)} for k in keys]
    return {"runs": runs, "params": params, "totals": totals}


def _report_summary(report):
    """The summary.csv beside a job's report, as recorded; {} when the report or the file is gone."""
    if not report:
        return {}
    d = report if os.path.isabs(report) else os.path.join(ROOT, report)
    p = os.path.join(d, "summary.csv")
    try:
        return metrics.read_kv(p) if os.path.isfile(p) else {}
    except (OSError, ValueError):
        return {}


BUNDLE_STAMP = (1980, 1, 1, 0, 0, 0)  # every member: a fixed time is what makes two exports byte-identical


def report_files(report):
    """Relative paths of every regular file under a report directory, sorted; a symlink out is skipped."""
    if not report or not os.path.isdir(report):
        return []
    base = os.path.realpath(report)
    out = []
    for dp, dns, fs in os.walk(base):
        dns.sort()
        for f in sorted(fs):
            p = os.path.realpath(os.path.join(dp, f))
            if p.startswith(base + os.sep) and os.path.isfile(p):
                out.append(os.path.relpath(p, base).replace(os.sep, "/"))
    return sorted(out)


def _zip_member(name):
    zi = zipfile.ZipInfo(name, date_time=BUNDLE_STAMP)
    zi.compress_type = zipfile.ZIP_DEFLATED
    zi.create_system = 0
    zi.external_attr = 0o644 << 16
    return zi


def bundle_params(job):
    """The parameters a bundle carries: the exact argv, the spec, and the saved set this run came from."""
    origin = job.origin if isinstance(job.origin, str) and job.origin else None
    saved = find_param(origin) if origin else None
    return {"run": job.id, "args": list(job.args), "spec": job.spec or {},
            "param_set": {"name": origin, "created": saved["created"] if saved else None} if origin else None}


def build_bundle(job):
    """(zip bytes, sha256 of those bytes) for one finished run, or BundleRefused with a status.

    Members are params.json, log.txt, every file of the report directory under report/, and a
    manifest.json of the others with size and SHA-256. Names are sorted and timestamps fixed, so a
    second export of an unchanged run is the same bytes."""
    if job.rc is None:
        raise BundleRefused(409, f"run {job.id} is still running; export it once it has finished")
    report = job.report
    if not report or not os.path.isdir(report):
        raise BundleRefused(404, f"run {job.id} has no report directory; there is nothing to export")
    base = os.path.realpath(report)
    current = report_files(base)
    missing = sorted(set(job.report_files or ()) - set(current))
    if missing:
        raise BundleRefused(409, "report file(s) gone since run %d finished: %s; the bundle is not written "
                                 "partially" % (job.id, ", ".join(missing)))
    if "summary.csv" not in current:
        raise BundleRefused(404, f"the report directory for run {job.id} has no summary.csv; there is "
                                 "nothing to export")
    members = {"params.json": (json.dumps(bundle_params(job), sort_keys=True, indent=2) + "\n").encode(),
               "log.txt": "".join(str(x) + "\n" for x in job.lines).encode()}
    for name in current:
        path = os.path.realpath(os.path.join(base, name))
        if not path.startswith(base + os.sep):
            raise BundleRefused(409, f"report file {name} resolves outside the report directory")
        try:
            with open(path, "rb") as f:
                members["report/" + name] = f.read()
        except OSError as e:
            raise BundleRefused(409, "report file %s disappeared while bundling (%s); the bundle is not "
                                     "written partially" % (name, e.strerror or e)) from e
    manifest = {"run": {"id": job.id, "args": list(job.args), "rc": job.rc, "started": job.started,
                        "ended": job.ended, "report": rel(base), "param_set": job.origin},
                "members": [{"path": n, "size": len(members[n]),
                             "sha256": hashlib.sha256(members[n]).hexdigest()} for n in sorted(members)]}
    members["manifest.json"] = (json.dumps(manifest, sort_keys=True, indent=2) + "\n").encode()
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for name in sorted(members):
            z.writestr(_zip_member(name), members[name])
    data = buf.getvalue()
    return data, hashlib.sha256(data).hexdigest()


def compare_source(ref):
    """The run a comparison names: a queued job by id, or a report directory under a served tree
    (`/files/reports/...`). None when neither exists."""
    if re.fullmatch(r"\d+", ref or ""):
        job = JOBS.get(int(ref))
        if job is None:
            return None
        return {"id": job.id, "spec": job.spec, "args": job.args, "started": job.started,
                "ended": job.ended, "summary": _report_summary(job.report)}
    tree, _, sub = (ref or "").removeprefix("/files/").partition("/")
    d = resolve(tree, sub) if ref.startswith("/files/") else None
    if d and os.path.isdir(d) and os.path.isfile(os.path.join(d, "summary.csv")):
        return {"id": ref, "spec": None, "args": None, "started": None, "ended": None,
                "summary": _report_summary(d)}
    return None


def noscript_html(rows=None, limit=50):
    """The leaderboard as plain HTML for a reader with JavaScript off: one <noscript> block the
    server puts in every page, so results are still listed when nothing on the page can run."""
    rows = leaderboard() if rows is None else rows

    def num(value, digits):
        try:
            return "{:,.{}f}".format(float(value), digits)
        except (TypeError, ValueError):
            return "-"

    rows = sorted(rows, key=lambda r: float(r.get("sharpe_annual") or 0), reverse=True)
    total = len(rows)
    shown = rows[:limit]
    if shown:
        body = "".join(
            '<tr><td>%s</td><td>%s</td><td>%s</td><td class="n">%s</td><td class="n">%s</td><td class="n">%s</td></tr>' % (
                html.escape(str(r.get("strategy") or "")), html.escape(str(r.get("symbol") or "")),
                html.escape(str(r.get("label") or "")), html.escape(num(r.get("summary", {}).get("total_usd"), 2)),
                html.escape(num(r.get("sharpe_annual"), 2)), html.escape(num(r.get("dsr"), 3)))
            for r in shown)
        table = ('<div class="scroll"><table><thead><tr><th>Strategy</th><th>Symbol</th><th>Run</th>'
                 '<th class="n">PnL USD</th><th class="n">Sharpe</th><th class="n">DSR</th></tr></thead><tbody>'
                 + body + '</tbody></table></div>')
        if total > len(shown):
            table += ('<p class="muted">Showing %d of %d reports; turn on JavaScript for all of them '
                      'and the tools.</p>' % (len(shown), total))
    else:
        table = '<p class="muted">No reports yet.</p>'
    return ('<noscript><div class="panel"><h2>Reports on disk, without JavaScript</h2>'
            '<p>The studio needs JavaScript to run tools and switch tabs. These reports are already on disk:</p>'
            + table + '</div></noscript>')


_TOOL_LISTS = {}


def tool_list(cmd):
    """Names and help printed by `lobiq strategies` / `lobiq quoters`, cached; empty without built tools."""
    if cmd not in _TOOL_LISTS:
        out = []
        if bin_dir():
            r = run_lobiq([cmd], timeout=30)
            for line in r.stdout.splitlines():
                m = re.match(r"^\s*(\S+)\s+(.*)$", line)
                if m:
                    out.append({"name": m[1].replace(":<arg>", ":"), "help": m[2]})
        if not out:
            return []  # not cached: tools built later are picked up
        _TOOL_LISTS[cmd] = out
    return _TOOL_LISTS[cmd]


def catalog():
    """Strategies and quoters with their keys. The built tools decide what exists; catalog.json adds
    keys and defaults, and stands in (marked unavailable) before anything is built."""
    with open(os.path.join(HERE, "catalog.json"), encoding="utf-8") as f:
        cat = json.load(f)
    out = {"venues": cat["venues"], "maker_keys": cat["maker_keys"], "recordings": recordings()}
    for kind, cmd in (("strategies", "strategies"), ("quoters", "quoters")):
        known = {e["name"]: e for e in cat[kind]}
        live = tool_list(cmd)
        if live:
            out[kind] = [dict(known.get(e["name"], {"keys": {}}), name=e["name"], help=e["help"], available=True) for e in live]
        else:
            out[kind] = [dict(e, available=False) for e in cat[kind]]
    return out


def recordings():
    """Live sessions a paper replay can run on: the bundled 20 minutes, then recorded live runs."""
    out = [{"id": "sample", "label": "Bundled: Polymarket, 2026-10-09 16:00, 20 minutes"}] if os.path.isdir(SAMPLE) else []
    out += [{"id": r["run"], "label": f"Live run {r['run']} ({r['status']})"} for r in list_runs()]
    return out


def paper_reports():
    """Paper replay reports (lobiq paper), newest first, with their summary."""
    out = []
    if not os.path.isdir(REPORTS):
        return out
    for name in sorted(os.listdir(REPORTS), reverse=True):
        d = os.path.join(REPORTS, name)
        if name.startswith("paper-") and os.path.isfile(os.path.join(d, "summary.csv")):
            out.append({"name": name, "summary": metrics.read_kv(os.path.join(d, "summary.csv")),
                        "report": rel(os.path.join(d, "report.html"))})
    return out


def parse_book(text):
    lines = text.splitlines()
    asks, bids = [], []
    for line in lines:
        m = re.match(r"^\s+(bid|ask)\s+([0-9.]+)\s+(\d+)$", line)
        if m:
            (bids if m[1] == "bid" else asks).append({"price": float(m[2]), "shares": int(m[3])})
    return {"header": lines[0] if lines else "", "asks": asks, "bids": bids}


def bin_dir():
    if os.environ.get("LOBIQ_BIN"):
        return os.environ["LOBIQ_BIN"]
    for c in ("bin", "build/native/apps", "build/release/apps"):
        if os.path.isfile(os.path.join(ROOT, c, "itch_backtest")):
            return os.path.join(ROOT, c)
    return None


def state():
    return {"data": DATA, "reports": REPORTS, "bin": bin_dir(), "days": list_days(), "runs": list_runs(),
            "jobs": [j.view(tail=3) for j in sorted(JOBS.values(), key=lambda j: -j.id)]}


MIME = {".html": "text/html; charset=utf-8", ".js": "text/javascript", ".css": "text/css", ".csv": "text/csv; charset=utf-8",
        ".tsv": "text/tab-separated-values; charset=utf-8", ".json": "application/json", ".svg": "image/svg+xml",
        ".png": "image/png", ".txt": "text/plain; charset=utf-8", ".log": "text/plain; charset=utf-8", ".md": "text/plain; charset=utf-8"}


class Handler(BaseHTTPRequestHandler):
    server_version = "lobiq-studio"

    def log_message(self, fmt, *a):
        if os.environ.get("LOBIQ_STUDIO_LOG"):
            super().log_message(fmt, *a)

    def _host_ok(self):
        host = (self.headers.get("Host") or "").lower()
        name = host.rsplit(":", 1)[0] if not host.startswith("[") else host.split("]")[0] + "]"
        return name in LOOPBACK

    def _send(self, code, body, ctype="application/json", extra=None):
        if isinstance(body, (dict, list)):
            body = json.dumps(body, allow_nan=False, default=str).encode()
        elif isinstance(body, str):
            body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _json(self, code, obj):
        self._send(code, json.loads(json.dumps(obj, default=str), parse_constant=lambda c: None))

    def _page(self):
        """The UI, with this process's capability token in its head. Serving the file verbatim would
        put the token nowhere and the UI could not mutate anything; a GET endpoint for it would hand
        the token to any page that can reach the port, which is the hole the token exists to close."""
        with open(os.path.join(STATIC, "index.html"), encoding="utf-8") as f:
            page = f.read().replace("<head>", "<head>\n" + TOKEN_META.format(TOKEN), 1)
        page = page.replace("<body>", "<body>\n" + noscript_html(), 1)
        self._send(200, page, "text/html; charset=utf-8")

    def _file(self, path):
        if not path or not os.path.isfile(path):
            return self._send(404, {"error": "not found"})
        with open(path, "rb") as f:
            self._send(200, f.read(), MIME.get(os.path.splitext(path)[1].lower(), "application/octet-stream"))

    def do_GET(self):
        if not self._host_ok():
            return self._send(403, {"error": "loopback only"})
        u = urllib.parse.urlsplit(self.path)
        q = dict(urllib.parse.parse_qsl(u.query))
        p = u.path
        try:
            if p in ("/", "/index.html"):
                return self._page()
            if p.startswith("/static/") and "/" not in p[8:]:
                return self._file(os.path.join(STATIC, p[8:]))
            if p == "/api/state":
                return self._json(200, state())
            if p == "/api/catalog":
                return self._json(200, catalog())
            if p == "/api/paper":
                return self._json(200, paper_reports())
            if p == "/api/params":
                return self._json(200, param_sets())
            if p == "/api/leaderboard":
                return self._json(200, leaderboard())
            if p == "/api/compare":
                a, b = q.get("a"), q.get("b")
                if not a or not b:
                    raise BadRequest("a and b are required")
                ra, rb = compare_source(a), compare_source(b)
                if ra is None or rb is None:
                    return self._send(404, {"error": f"no run {a if ra is None else b}"})
                return self._json(200, compare_payload(ra, rb))
            if p == "/api/report":
                tree, _, sub = q.get("path", "").removeprefix("/files/").partition("/")
                d = resolve(tree, sub)
                e = report_entry(d, bootstrap=True) if d and os.path.isdir(d) else None
                return self._json(200, e) if e else self._send(404, {"error": "no report there"})
            if p == "/api/results":
                return self._json(200, result_docs())
            if p.startswith("/api/results/"):
                name = urllib.parse.unquote(p[len("/api/results/"):])
                try:
                    src = read_result(name)
                except OSError:
                    src = None
                if src is None:
                    return self._send(404, {"error": "no such result"})
                return self._send(200, render.document(src), "text/html; charset=utf-8")
            if p == "/api/reportpage":
                # Only a report.html from a served tree, sandboxed: the studio shows it in a frame
                # instead of linking out to a path the browser would open from disk.
                tree, _, sub = q.get("path", "").removeprefix("/files/").partition("/")
                path = resolve(tree, sub)
                if not path or os.path.basename(path) != "report.html" or not os.path.isfile(path):
                    return self._send(404, {"error": "no report page there"})
                with open(path, "rb") as f:
                    body = f.read()
                return self._send(200, body, MIME[".html"], extra={"Content-Security-Policy": "sandbox"})
            if p == "/api/bundle" or p.startswith("/api/bundle/"):
                m = re.fullmatch(r"/api/bundle/(\d+)", p)
                if not m:
                    return self._send(404, {"error": "bundle: /api/bundle/<job id>"})
                job = JOBS.get(int(m[1]))
                if not job:
                    return self._send(404, {"error": "no such job"})
                try:
                    data, digest = build_bundle(job)
                except BundleRefused as e:
                    return self._send(e.status, {"error": e.message})
                return self._send(200, data, "application/zip", extra={
                    "Content-Disposition": f'attachment; filename="{job.id}-bundle.zip"',
                    "X-Bundle-Digest": digest})
            if p == "/api/markov":
                r = run_lobiq(lobiq_args(dict(q, kind="markov")), timeout=600)
                if r.returncode != 0:
                    return self._json(400, {"error": (r.stderr or r.stdout).strip()[-500:]})
                return self._json(200, json.loads(r.stdout))
            if p == "/api/book":
                spec = dict(q, kind="book")
                r = run_lobiq(lobiq_args(spec), timeout=120)
                if r.returncode != 0:
                    return self._json(400, {"error": (r.stderr or r.stdout).strip()[-500:]})
                return self._json(200, parse_book(r.stdout))
            m = re.match(r"^/api/jobs/(\d+)(/stream)?$", p)
            if m:
                job = JOBS.get(int(m[1]))
                if not job:
                    return self._send(404, {"error": "no such job"})
                return self._stream(job) if m[2] else self._json(200, job.view())
            if p.startswith("/files/"):
                tree, _, sub = p[7:].partition("/")
                path = resolve(tree, sub)
                if path and os.path.isdir(path):
                    path = os.path.join(path, "index.html") if os.path.isfile(os.path.join(path, "index.html")) else os.path.join(path, "report.html")
                return self._file(path)
            return self._send(404, {"error": "not found"})
        except BadRequest as e:
            return self._json(400, {"error": str(e)})
        except subprocess.TimeoutExpired:
            return self._json(504, {"error": "timed out"})

    def _reader_gone(self):
        """True when the browser has closed its end of this stream.

        A write is not a reliable test: the first write after a close lands in the socket buffer and
        returns happily, and the story's keepalive only comes around every 15 s, so a run could sit
        there for a quarter of a minute after its reader left. A closed peer is readable *now*, with
        the peek returning EOF, which is a fact about the connection rather than a guess about it.
        """
        try:
            readable, _, _ = select.select([self.connection], [], [], 0)
        except (OSError, ValueError):
            return True
        if not readable:
            return False
        try:
            return self.connection.recv(1, socket.MSG_PEEK) == b""
        except (BlockingIOError, InterruptedError):
            return False
        except OSError:
            return True

    def _stream(self, job):
        """Server-sent events: one 'line' event per output line, then 'done' with the exit code."""
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        sent = 0
        try:
            while True:
                with job.cond:
                    # Half a second, so a reader that leaves is noticed in half a second rather than at
                    # the next keepalive. The check is one select() and a peek, not a poll of the tool.
                    while sent == len(job.lines) and job.rc is None:
                        if self._reader_gone():
                            raise ReaderGone
                        job.cond.wait(0.5)
                    new, rc = job.lines[sent:], job.rc
                for line in new:
                    self.wfile.write(f"event: line\ndata: {json.dumps(line)}\n\n".encode())
                sent += len(new)
                if rc is not None and sent == len(job.lines):
                    self.wfile.write(f"event: done\ndata: {json.dumps(job.view(tail=0))}\n\n".encode())
                    self.wfile.flush()
                    return
                if not new:
                    self.wfile.write(b": keepalive\n\n")
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, ReaderGone):
            # The tab closed or navigated away: nobody is reading this run any more, so stop it rather
            # than leave a tool writing into a pipe that no longer has a reader.
            job.terminate("the reader disconnected")

    def do_POST(self):
        # Read the body before any refusal: closing with unread bytes resets the connection.
        try:
            n = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            n = -1
        if not 0 <= n <= 65536:
            self.close_connection = True
            return self._send(413, {"error": "body too large or bad length"})
        raw = self.rfile.read(n)
        if not self._host_ok():
            return self._send(403, {"error": "loopback only"})
        origin = self.headers.get("Origin")
        if origin and urllib.parse.urlsplit(origin).netloc.lower() != (self.headers.get("Host") or "").lower():
            return self._send(403, {"error": "cross-origin request refused"})
        if (self.headers.get("Content-Type") or "").split(";")[0].strip() != "application/json":
            return self._send(415, {"error": "send application/json"})
        # The capability token, last of the refusals so a page that got the others right is told what is
        # actually missing. compare_digest keeps the check from leaking the token through timing.
        if not hmac.compare_digest(self.headers.get("X-Lobiq-Token") or "", TOKEN):
            return self._send(401, {"error": "missing or stale capability token: reload the studio page"})
        try:
            body = json.loads(raw or b"{}")
            if not isinstance(body, dict):
                raise BadRequest("send a JSON object")
            p = self.path
            if p == "/api/jobs":
                broken = bash_problem()
                if broken:
                    # A job that cannot start is better refused than half-started: the 503 says which
                    # shell is missing, and the page shows it as the run's error.
                    return self._send(503, {"error": broken})
                return self._json(201, start_job(body).view())
            m = re.match(r"^/api/jobs/(\d+)/cancel$", p)
            if m:
                job = JOBS.get(int(m[1]))
                if not job:
                    return self._send(404, {"error": "no such job"})
                if job.rc is None:
                    job.terminate("cancelled")
                return self._json(200, {"ok": True})
            if p == "/api/params":
                return self._json(201, save_param_set(body.get("name"), body.get("spec"), body.get("overwrite") is True))
            m = re.match(r"^/api/params/([^/]+)/(run|delete)$", p)
            if m:
                pid = urllib.parse.unquote(m[1])
                if m[2] == "delete":
                    if not delete_param_set(pid):
                        return self._send(404, {"error": "no such set"})
                    return self._json(200, {"ok": True})
                if find_param(pid) is None:
                    return self._send(404, {"error": "no such set"})
                broken = bash_problem()
                if broken:
                    return self._send(503, {"error": broken})
                job = run_param_set(pid)
                if job is None:
                    return self._send(404, {"error": "no such set"})
                return self._json(201, job.view())
            if p == "/api/kill":
                run = field(body, "run", "run")
                d = os.path.join(TREES["live"], run)
                if not os.path.isdir(d):
                    raise BadRequest("no such run")
                open(os.path.join(d, "KILL"), "a").close()  # pm_exec polls for this file and trips the switch
                return self._json(200, {"ok": True})
            return self._send(404, {"error": "not found"})
        except Busy as e:
            # 429 with the reason and a pause: a studio with four runs going is not broken, it is full.
            return self._send(429, {"error": str(e)}, extra={"Retry-After": "30"})
        except Conflict as e:
            return self._json(409, {"error": str(e)})
        except StoreError as e:
            return self._json(500, {"error": str(e)})
        except (BadRequest, ValueError) as e:
            return self._json(400, {"error": str(e)})


BOOK_SECONDS = 120  # the snapshot's order book steps through 10:00:00 to 10:01:59


def demo_results():
    """Every tool the studio can run, run once on the stored days (synthetic in CI) for the snapshot: the
    Analysis tab's outputs, the Prediction tab's Markov chains and the Order book tab's books, so the
    published page shows real results where it cannot run anything."""
    days = list_days()
    demo = {"days": days, "analysis": {}, "markov": {}, "book": {}}
    if not days or not bin_dir():
        return demo
    d0, d1 = days[0]["day"], days[-1]["day"]
    models = {"train": d0, "test": d1, "symbols": "QRSIM"}
    specs = {
        "surveil": {"day": d0}, "bestex": {"day": d0}, "replay": {"day": d0},
        "mlofi": {"day": d0, "symbols": "QRSIM"}, "realism": {"day": d0, "symbol": "QRSIM"},
        "leadlag": {"days": d0, "pairs": "QRSIM:QRSIM"}, "study": {"train": d0, "test": d1},
        "vol": models, "hawkes": models, "regime": models, "alpha": dict(models, generations="10"),
        "options": {"right": "put", "spot": "100", "strike": "105", "years": "1", "rate": "0.05", "yield": "0", "vol": "0.25"},
        "surface": {"chain": "sample", "rate": "0.04"},
    }
    for kind, spec in specs.items():
        args = lobiq_args(dict(spec, kind=kind))
        r = run_lobiq(args, timeout=1800)
        # No machine paths in the page: repository files relative to it, the data directory by its variable.
        shown = [os.path.relpath(a, ROOT).replace(os.sep, "/") if a.startswith(ROOT) else
                 "$LOBIQ_DATA" + a[len(DATA):].replace(os.sep, "/") if a.startswith(DATA) else a for a in args]
        text = (r.stdout or r.stderr).replace(ROOT + os.sep, "").replace(DATA, "$LOBIQ_DATA")
        demo["analysis"][kind] = {"command": "lobiq " + " ".join(shown), "rc": r.returncode, "text": text}
    for d in days:
        r = run_lobiq(lobiq_args({"kind": "markov", "day": d["day"], "symbol": "QRSIM", "buckets": "5"}), timeout=600)
        try:
            demo["markov"][f"{d['day']}|QRSIM|5"] = json.loads(r.stdout)
        except ValueError:
            pass
    for s in range(BOOK_SECONDS):
        t = f"10:{s // 60:02d}:{s % 60:02d}"
        r = run_lobiq(lobiq_args({"kind": "book", "day": d0, "symbol": "QRSIM", "time": t, "levels": "10"}), timeout=120)
        if r.returncode == 0:
            demo["book"][f"{d0}|QRSIM|{t}|10"] = parse_book(r.stdout)
    return demo


def snapshot(out, demo=False):
    """Read-only copy of the UI over the reports in OUT, at OUT/studio/: static files, no server. With demo,
    also every tool's output on the stored days (demo_results)."""
    out = os.path.abspath(out)
    for k in TREES:
        TREES[k] = out if k == "out" else os.path.join(out, ".none")
    dest = os.path.join(out, "studio")
    os.makedirs(os.path.join(dest, "static"), exist_ok=True)
    for f in os.listdir(STATIC):
        shutil.copy(os.path.join(STATIC, f), os.path.join(dest, "static", f))
    with open(os.path.join(STATIC, "index.html"), encoding="utf-8") as f:
        page = f.read().replace("<head>", '<head>\n<meta name="lobiq-snapshot" content="1">', 1)
    rows = []
    for d in find_reports():
        e = report_entry(d, bootstrap=True)
        if e:
            rows.append(e)
    groups = {}
    for r in rows:
        groups.setdefault((r["group"], r["symbol"]), []).append(r)
    for runs in groups.values():
        metrics.deflate(runs)
    page = page.replace("<body>", "<body>\n" + noscript_html(rows), 1)
    with open(os.path.join(dest, "index.html"), "w", encoding="utf-8") as f:
        f.write(page)
    # /files/out/X is ../X from OUT/studio/.
    data = {"state": {"data": "snapshot", "reports": "", "bin": "snapshot", "days": [], "runs": [], "jobs": []},
            "leaderboard": rows, "catalog": catalog(), "paper": [], "results": result_docs(),
            "results_html": {name: render.document(read_result(name) or "") for name in result_names()}}
    if demo:
        data["demo"] = demo_results()
        data["state"]["days"] = data["demo"]["days"]
    text = json.dumps(json.loads(json.dumps(data, default=str), parse_constant=lambda c: None), allow_nan=False)
    with open(os.path.join(dest, "snapshot.json"), "w", encoding="utf-8") as f:
        f.write(text.replace('"/files/out/', '"../'))
    print(f"studio snapshot: {dest}/index.html ({len(rows)} reports)")


def main(argv=None):
    ap = argparse.ArgumentParser(prog="lobiq studio", description="Local web UI for the lobiq toolkit.")
    ap.add_argument("--port", type=int, default=int(os.environ.get("LOBIQ_STUDIO_PORT", 8000)))
    ap.add_argument("--bind", default="127.0.0.1", help="address to listen on (0.0.0.0 inside a container)")
    ap.add_argument("--snapshot", metavar="OUT", help="write a read-only copy of the UI over the reports in OUT and exit")
    ap.add_argument("--demo", action="store_true", help="with --snapshot: also run every tool on the stored days and embed the results")
    a = ap.parse_args(argv)
    if a.snapshot:
        return snapshot(a.snapshot, a.demo)
    broken = bash_problem()
    if broken:
        print(f"studio: {broken}", file=sys.stderr, flush=True)
        return 2
    srv = ThreadingHTTPServer((a.bind, a.port), Handler)
    srv.daemon_threads = True
    print(f"lobiq studio on http://127.0.0.1:{srv.server_address[1]}/  (data {DATA}, Ctrl-C stops)", flush=True)

    def on_signal(signum, _frame):
        raise KeyboardInterrupt(f"signal {signum}")

    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            signal.signal(sig, on_signal)
        except (ValueError, OSError):  # not the main thread, or a platform without the signal
            pass
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        # Whatever this server started, it stops: a tool left running after the UI is gone is a process
        # the person using the studio can no longer see or stop.
        srv.server_close()
        n = stop_all("studio stopped")
        if n:
            print(f"studio: stopped {n} running job{'s' if n != 1 else ''}", flush=True)
        save_index()  # what finished, for the queue the next start lists


if __name__ == "__main__":
    main()
