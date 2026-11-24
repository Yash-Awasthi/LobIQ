// Saved parameter sets (server.save_param_set, load_params, run_param_set, the handler): a set keeps
// the exact argv a run gets, a duplicate name is a 409, one click reuses start_job, a corrupt store is
// renamed and the studio still starts. DOM-free: drives the handlers directly.
// Run: node studio/test_params.mjs
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const studio = fileURLToPath(new URL('.', import.meta.url));
const data = mkdtempSync(join(tmpdir(), 'lobiq-params-'));
const store = join(data, 'studio-params.json');

const py = String.raw`
import json, os, sys, threading, urllib.error, urllib.parse, urllib.request
sys.path.insert(0, sys.argv[1])
import server

mode = sys.argv[2]
if mode == "corrupt":
    print(json.dumps({"sets": server.param_sets(),
                      "corrupt": os.path.exists(server.PARAMS_FILE + ".corrupt"),
                      "store": os.path.basename(server.PARAMS_FILE)}))
    raise SystemExit(0)

spec = {"kind": "backtest", "day": "2026-10-09", "symbols": "QRSIM", "strategy": "microprice",
        "params": ["edge=2"]}
out = {}
out["saved"] = server.save_param_set("microprice intc", spec, False)
out["sets"] = server.param_sets()
try:
    server.save_param_set("microprice intc", spec, False)
    out["duplicate"] = None
except server.Conflict:
    out["duplicate"] = "conflict"

spec2 = dict(spec, params=["edge=3"])
out["replaced"] = server.save_param_set("microprice intc", spec2, True)
out["after_replace"] = server.param_sets()

# One click reuses start_job; the process spawn is faked so the test runs no tool.
spawned = {}
class FakeProc:
    def __init__(self, argv):
        self.argv = argv
        self.stdout = iter(())
    def wait(self):
        return 0
def fake(argv):
    spawned["argv"] = argv
    return FakeProc(argv)
server._group_popen = fake
job = server.run_param_set("microprice intc")
out["job_args"] = job.args
out["job_spec"] = job.spec
out["spawn_argv"] = spawned.get("argv")

httpd = server.ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
port = httpd.server_address[1]
threading.Thread(target=httpd.serve_forever, daemon=True).start()

def head():
    return {"Content-Type": "application/json", "X-Lobiq-Token": server.TOKEN}

def post(path, obj):
    req = urllib.request.Request("http://127.0.0.1:%d%s" % (port, path),
        data=json.dumps(obj).encode(), method="POST", headers=head())
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        body = e.read().decode()
        e.close()
        return e.code, body

def get(path):
    with urllib.request.urlopen("http://127.0.0.1:%d%s" % (port, path), timeout=10) as r:
        return r.status, r.read().decode()

out["http_duplicate"] = post("/api/params", {"name": "microprice intc", "spec": spec})[0]
status, body = get("/api/params")
out["http_list_status"] = status
out["http_list"] = json.loads(body)
out["http_missing_run"] = post("/api/params/no-such-set/run", {})[0]
out["http_delete"] = post("/api/params/" + urllib.parse.quote("microprice intc") + "/delete", {})[0]
out["http_missing_delete"] = post("/api/params/no-such-set/delete", {})[0]
out["store"] = os.path.basename(server.PARAMS_FILE)
print(json.dumps(out))
`;

const run = mode => JSON.parse(execFileSync('python', ['-c', py, studio, mode],
  {env: {...process.env, LOBIQ_DATA: data}, encoding: 'utf8'}));

try {
  const r = run('store');

  // Saved and listed: the name, its creation time, and the argv the queue would receive.
  assert.equal(r.store, 'studio-params.json');
  assert.equal(r.saved.name, 'microprice intc');
  assert.ok(r.saved.created > 0, 'a creation time is recorded');
  assert.deepEqual(r.saved.args, ['backtest', '2026-10-09', 'QRSIM', 'microprice', 'edge=2']);
  assert.deepEqual(r.sets.map(s => s.name), ['microprice intc']);
  assert.deepEqual(r.sets[0].args, r.saved.args);

  // A duplicate name is refused, and the HTTP endpoint says 409 rather than overwriting.
  assert.equal(r.duplicate, 'conflict');
  assert.equal(r.http_duplicate, 409);
  assert.deepEqual(r.replaced.args, ['backtest', '2026-10-09', 'QRSIM', 'microprice', 'edge=3']);
  assert.equal(r.after_replace.length, 1);

  // One click goes through start_job with the stored argv, not a recomputed one.
  assert.deepEqual(r.job_args, r.replaced.args);
  assert.deepEqual(r.spawn_argv.slice(-r.job_args.length), r.replaced.args);
  assert.equal(r.job_spec.params[0], 'edge=3');
  assert.deepEqual(r.http_list, [{id: 'microprice intc', name: 'microprice intc',
    args: r.replaced.args, created: r.replaced.created}]);

  // A missing set id is a 404, for a run and for a delete.
  assert.equal(r.http_missing_run, 404);
  assert.equal(r.http_missing_delete, 404);
  assert.equal(r.http_delete, 200);

  // A corrupt store is renamed once and the studio starts with an empty list.
  writeFileSync(store, '{"name": "half a record');
  const c = run('corrupt');
  assert.deepEqual(c.sets, []);
  assert.equal(c.corrupt, true);

  console.log('params ok: save/list, duplicate 409, run-from-set args exact, corrupt store renamed, missing set 404');
} finally {
  rmSync(data, {recursive: true, force: true});
}
