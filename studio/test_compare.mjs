// The comparison helper (server.compare_payload): two runs side by side, a field a run never recorded
// stays null, and throughput appears only when a real elapsed time was recorded. DOM-free.
// Run: node studio/test_compare.mjs
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {mkdtempSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const studio = fileURLToPath(new URL('.', import.meta.url));
const data = mkdtempSync(join(tmpdir(), 'lobiq-compare-'));

const py = String.raw`
import json, sys
sys.path.insert(0, sys.argv[1])
import server
print(json.dumps(server.compare_payload(*json.loads(sys.argv[2]))))
`;
const payload = pair => JSON.parse(execFileSync('python', ['-c', py, studio, JSON.stringify(pair)],
  {env: {...process.env, LOBIQ_DATA: data}, encoding: 'utf8'}));

// One run with its clock, one restored without it. Both carry a parameter list and a report summary.
const timed = {
  id: 7,
  spec: {kind: 'backtest', day: 'S20261009', symbols: 'QRSIM', strategy: 'microprice', params: ['fees=0.5', 'edge=2']},
  args: ['backtest', 'S20261009', 'QRSIM', 'microprice', 'fees=0.5', 'edge=2'],
  started: 1000, ended: 1002.5,
  summary: {total_usd: '40.00', fees_usd: '-10.00', fills: '4', events: '1000', volume_shares: '400'},
};
const untimed = {
  id: 3,
  spec: {kind: 'backtest', day: 'S20261010', symbols: 'QRSIM', strategy: 'microprice', params: ['fees=0.25', 'edge=2']},
  args: ['backtest', 'S20261010', 'QRSIM', 'microprice', 'fees=0.25', 'edge=2'],
  started: null, ended: null,
  summary: {total_usd: '12.50', fills: '2', events: '500'},
};

try {
  const c = payload([timed, untimed]);

  // Two columns: every parameter row carries a value for both runs.
  assert.equal(c.runs.length, 2);
  assert.equal(c.params.length, 5);
  for (const p of c.params) assert.ok('a' in p && 'b' in p, `parameter ${p.name} has both columns`);

  // Parameters that differ are marked; the ones that agree are not.
  const byName = name => c.params.find(p => p.name === name);
  assert.equal(byName('day').differ, true);
  assert.equal(byName('params').differ, true);
  assert.equal(byName('kind').differ, false);
  assert.equal(byName('strategy').differ, false);

  // Throughput is events per second, only from the timed run's real elapsed time.
  assert.equal(c.runs[0].elapsed_s, 2.5);
  assert.equal(c.runs[0].throughput.events, 1000);
  assert.equal(c.runs[0].throughput.per_s, 1000 / 2.5);
  assert.equal(c.runs[1].elapsed_s, null);
  assert.equal(c.runs[1].throughput, null);
  assert.match(c.runs[1].not_recorded.throughput, /elapsed time was not recorded/);

  // Totals are carried through exactly as the report wrote them.
  assert.equal(c.runs[0].totals.total_usd, '40.00');
  assert.equal(c.runs[0].totals.volume_shares, '400');
  assert.equal(c.runs[1].totals.total_usd, '12.50');
  assert.equal(c.totals.find(t => t.name === 'total_usd').a, '40.00');
  assert.equal(c.totals.find(t => t.name === 'total_usd').b, '12.50');

  // Nothing invented: an absent total is null, and the untimed run gets no number of any kind.
  assert.equal(c.totals.find(t => t.name === 'volume_shares').b, null);
  assert.ok(!c.totals.some(t => t.name === 'volume_shares' && t.b === '0'));
  assert.ok(!c.totals.some(t => t.name === 'cancels'), 'unrecorded totals are not listed at all');
  assert.ok(!/NaN|Infinity/.test(JSON.stringify(c)));

  // A report directory on disk has no parameter file and no elapsed time: both say so.
  const disk = {id: '/files/reports/backtest-x', spec: null, args: null, started: null, ended: null,
    summary: {total_usd: '7.00', events: '700'}};
  const d = payload([timed, disk]);
  assert.equal(d.runs[1].parameters, null);
  assert.match(d.runs[1].not_recorded.parameters, /no parameter file/);
  assert.equal(d.runs[1].throughput, null);
  assert.equal(d.runs[1].totals.total_usd, '7.00');
  assert.equal(d.params.find(p => p.name === 'day').b, null);

  console.log('compare ok: two columns, differing parameters marked, throughput only from recorded elapsed time');
} finally {
  rmSync(data, {recursive: true, force: true});
}
