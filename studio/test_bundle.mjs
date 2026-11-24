// Run bundles (server.build_bundle, /api/bundle/<id>): one zip of a finished run's params, log, every
// report file and a manifest of sizes and SHA-256. Members are ordered and stamped fixed, so two
// exports are byte-identical; a run still going, without a report, or with a file gone is refused.
// DOM-free: builds a synthetic run under a temp LOBIQ_DATA and drives the helper and the handler.
// Run: node studio/test_bundle.mjs
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {mkdtempSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const studio = fileURLToPath(new URL('.', import.meta.url));
const data = mkdtempSync(join(tmpdir(), 'lobiq-bundle-'));

const py = String.raw`
import hashlib, io, json, os, sys, threading, urllib.error, urllib.request, zipfile
sys.path.insert(0, sys.argv[1])
import server

report = os.path.join(server.DATA, "reports", "backtest-S010125-QRSIM-microprice")
os.makedirs(report, exist_ok=True)
files = {
    "report.html": "<title>Backtest: microprice on S010125</title>\n",
    "summary.csv": "total_usd,fills,events\n40.00,4,1000\n",
    "fills.csv": "time,price,shares\n10:00:01,100.5,10\n",
    "pnl_minutes.csv": "minute,pnl\n0,10\n1,30\n",
}
for name, text in files.items():
    with open(os.path.join(report, name), "w") as f:
        f.write(text)

spec = {"kind": "backtest", "day": "S010125", "symbols": "QRSIM", "strategy": "microprice",
        "params": ["edge=2"]}
saved = server.save_param_set("microprice intc", spec)
rec = {"id": 7, "spec": spec, "args": saved["args"], "rc": 0, "stopped": None,
       "started": 1000.0, "ended": 1002.5, "report": report, "origin": "microprice intc",
       "lines": ["$ lobiq " + " ".join(saved["args"]), "report: " + report + "/report.html"],
       "report_files": server.report_files(report)}
job = server.Job.restored(rec)

first, digest1 = server.build_bundle(job)
second, digest2 = server.build_bundle(job)
z = zipfile.ZipFile(io.BytesIO(first))
names = z.namelist()
manifest = json.loads(z.read("manifest.json"))
hashes_ok = all(
    hashlib.sha256(z.read(m["path"])).hexdigest() == m["sha256"] and len(z.read(m["path"])) == m["size"]
    for m in manifest["members"])
report_exact = all(
    z.read("report/" + name) == open(os.path.join(report, name), "rb").read() for name in files)

unfinished = server.Job.restored(dict(rec, id=8))
unfinished.rc = None
no_report = server.Job.restored(dict(rec, id=9, report=None, report_files=[]))
server.JOBS.update({7: job, 8: unfinished, 9: no_report})

refused = {}
for jid, candidate in ((8, unfinished), (9, no_report)):
    try:
        server.build_bundle(candidate)
        refused[jid] = {"code": None, "message": ""}
    except server.BundleRefused as e:
        refused[jid] = {"code": e.status, "message": e.message}

httpd = server.ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
port = httpd.server_address[1]
threading.Thread(target=httpd.serve_forever, daemon=True).start()

def get(path):
    try:
        with urllib.request.urlopen("http://127.0.0.1:%d%s" % (port, path), timeout=10) as r:
            return r.status, r.read(), dict(r.headers)
    except urllib.error.HTTPError as e:
        body = e.read()
        e.close()
        return e.code, body, {}

status, body, headers = get("/api/bundle/7")
http_ok = (status == 200 and body == first
           and headers.get("X-Bundle-Digest") == digest1
           and "7-bundle.zip" in (headers.get("Content-Disposition") or "")
           and (headers.get("Content-Type") or "").startswith("application/zip"))
http_unfinished = get("/api/bundle/8")
http_no_report = get("/api/bundle/9")
http_missing = get("/api/bundle/999")[0]

os.remove(os.path.join(report, "report.html"))
deleted = {"code": None, "message": "", "names": None}
try:
    gone, _ = server.build_bundle(job)
    deleted["names"] = zipfile.ZipFile(io.BytesIO(gone)).namelist()
except server.BundleRefused as e:
    deleted = {"code": e.status, "message": e.message, "names": None}

print(json.dumps({
    "digest1": digest1, "digest2": digest2,
    "same_bytes": first == second, "same_digest": digest1 == digest2,
    "names": names, "hashes_ok": hashes_ok, "report_exact": report_exact,
    "manifest": manifest,
    "params": json.loads(z.read("params.json")),
    "log": z.read("log.txt").decode(),
    "stamps": sorted({zi.date_time for zi in z.infolist()}),
    "refused": refused,
    "http_ok": http_ok,
    "http_unfinished": [http_unfinished[0], http_unfinished[1].decode()],
    "http_no_report": [http_no_report[0], http_no_report[1].decode()],
    "http_missing": http_missing, "deleted": deleted,
    "written": list(files),
}))
`;

const out = JSON.parse(execFileSync('python', ['-c', py, studio],
  {env: {...process.env, LOBIQ_DATA: data}, encoding: 'utf8'}));

try {
  // Every report file is in the zip, exactly the bytes on disk, under report/.
  const expected = out.written.map(n => 'report/' + n);
  assert.ok(expected.every(n => out.names.includes(n)), 'every report file is a member');
  assert.ok(out.names.includes('params.json') && out.names.includes('log.txt'));
  assert.ok(out.names.includes('manifest.json'));
  assert.ok(out.report_exact, 'report bytes match the files on disk');

  // The manifest lists each other member with its real size and SHA-256.
  assert.equal(out.hashes_ok, true);
  assert.deepEqual(out.manifest.members.map(m => m.path),
    out.names.filter(n => n !== 'manifest.json'));
  for (const m of out.manifest.members) assert.match(m.sha256, /^[0-9a-f]{64}$/);

  // The exact argv and the saved set it came from are in the bundle, and so is the log.
  assert.deepEqual(out.params.args, ['backtest', 'S010125', 'QRSIM', 'microprice', 'edge=2']);
  assert.equal(out.params.param_set.name, 'microprice intc');
  assert.ok(out.params.param_set.created > 0);
  assert.match(out.log, /report: .*report\.html/);

  // Fixed timestamps on every member, and two exports are byte-identical.
  assert.deepEqual(out.stamps, [[1980, 1, 1, 0, 0, 0]]);
  assert.equal(out.same_bytes, true, 'two exports are the same bytes');
  assert.equal(out.same_digest, true);
  assert.equal(out.digest1, out.digest2);

  // HTTP: the zip, its filename and digest header; refusals carry a status, not an empty zip.
  assert.equal(out.http_ok, true);
  assert.equal(out.refused['8'].code, 409);
  assert.match(out.refused['8'].message, /still running/);
  assert.equal(out.refused['9'].code, 404);
  assert.match(out.refused['9'].message, /no report directory/);
  assert.equal(out.http_unfinished[0], 409);
  assert.match(out.http_unfinished[1], /still running/);
  assert.equal(out.http_no_report[0], 404);
  assert.match(out.http_no_report[1], /no report directory/);
  assert.equal(out.http_missing, 404);

  // A file deleted after the run finished is refused, never zipped partially.
  assert.equal(out.deleted.code, 409);
  assert.match(out.deleted.message, /report\.html/);
  assert.equal(out.deleted.names, null);

  console.log('bundle ok: params, log and every report file zipped with manifest hashes, two exports byte-identical, unfinished and file-gone runs refused');
} finally {
  rmSync(data, {recursive: true, force: true});
}
