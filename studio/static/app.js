'use strict';
import {chart, frame, palette, PALETTE} from './charts.js';
const $ = (s, el = document) => el.querySelector(s);
const $$ = (s, el = document) => [...el.querySelectorAll(s)];
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c]));
const fmt = (x, d = 2) => x == null || Number.isNaN(x) ? '–' : Number(x).toLocaleString(undefined, {minimumFractionDigits: d, maximumFractionDigits: d});
const bytes = n => n > 1e9 ? fmt(n / 1e9, 1) + ' GB' : n > 1e6 ? fmt(n / 1e6, 1) + ' MB' : fmt(n / 1e3, 0) + ' kB';
const lines = s => s.split('\n').map(x => x.trim()).filter(Boolean);
const sign = x => x == null ? '' : x > 0 ? 'pos' : x < 0 ? 'neg' : '';
const setState = (el, kind, msg, lines) => { if (el) el.innerHTML = LobiqUI.stateHtml(kind, msg, lines); };
const reveal = el => LobiqUI.reveal(el);

// A snapshot (lobiq studio --snapshot) is static files: reads come from snapshot.json, writes are refused.
const SNAP = !!document.querySelector('meta[name=lobiq-snapshot]');
let SNAPDATA = null;
async function api(path, body) {
  if (SNAP) {
    SNAPDATA ??= await (await fetch('snapshot.json')).json();
    const found = !body && ({'/api/state': SNAPDATA.state, '/api/leaderboard': SNAPDATA.leaderboard, '/api/catalog': SNAPDATA.catalog,
      '/api/paper': SNAPDATA.paper, '/api/results': SNAPDATA.results}[path]
      ?? (path.startsWith('/api/report?path=') && SNAPDATA.leaderboard.find(r => r.path === decodeURIComponent(path.slice(17)))));
    if (found) return found;
    // Markov chains and books the snapshot precomputed (server.py demo_results).
    const q = new URLSearchParams(path.split('?')[1] || '');
    const demo = SNAPDATA.demo || {};
    if (path.startsWith('/api/markov?') && demo.markov?.[`${q.get('day')}|${q.get('symbol')}|${q.get('buckets')}`])
      return demo.markov[`${q.get('day')}|${q.get('symbol')}|${q.get('buckets')}`];
    if (path.startsWith('/api/book?')) {
      const b = demo.book?.[`${q.get('day')}|${q.get('symbol')}|${(q.get('time') || '').slice(0, 8)}|${q.get('levels')}`];
      if (b) return b;
      if (demo.book && Object.keys(demo.book).length)
        throw new Error('Read-only snapshot: books are precomputed for QRSIM, 10 levels, 10:00:00 to 10:01:59; run lobiq studio locally for any symbol and time');
    }
    if (path.startsWith('/api/markov?') && demo.markov && Object.keys(demo.markov).length)
      throw new Error('Read-only snapshot: precomputed for QRSIM with 5 buckets; run lobiq studio locally for other settings');
    throw new Error('Read-only snapshot: run lobiq studio locally for this');
  }
  // The capability token the server put in this page's head. It is what distinguishes the studio's own
  // UI from any other page that can reach 127.0.0.1; a snapshot has none, and refuses writes anyway.
  const TOKEN = document.querySelector('meta[name=lobiq-token]')?.content || '';
  const r = await fetch(path, body ? {method: 'POST', headers: {'Content-Type': 'application/json', 'X-Lobiq-Token': TOKEN}, body: JSON.stringify(body)} : {});
  const j = await r.json().catch(() => ({error: r.statusText}));
  if (!r.ok) throw new Error(j.error || r.statusText);
  return j;
}

// Theme: auto follows the system; the choice is a per-browser convenience.
const THEMES = ['auto', 'light', 'dark'];
function setTheme(t) {
  if (t === 'auto') delete document.documentElement.dataset.theme;
  else document.documentElement.dataset.theme = t;
  $('#theme').textContent = 'Theme: ' + t;
  try { localStorage.setItem('lobiq-theme', t); } catch {}
}
let savedTheme = 'auto';
try { savedTheme = localStorage.getItem('lobiq-theme') || 'auto'; } catch {}
setTheme(THEMES.includes(savedTheme) ? savedTheme : 'auto');
$('#theme').onclick = () => setTheme(THEMES[(THEMES.indexOf($('#theme').textContent.slice(7)) + 1) % 3]);

// A failed tool carries its own tail; data-copy is delegated so re-rendered blocks keep working.
document.addEventListener('click', e => {
  const b = e.target.closest && e.target.closest('[data-copy]');
  if (!b) return;
  const pre = b.parentElement.querySelector('pre');
  LobiqUI.copyText(pre ? pre.textContent : '').then(ok => toast(ok ? 'Copied' : 'Copy failed', !ok));
});

function toast(msg, bad) {
  const t = document.createElement('div');
  t.className = 'toast' + (bad ? ' bad' : '');
  t.textContent = msg;
  document.body.append(t);
  setTimeout(() => t.remove(), 5000);
}

// Tabs, remembered in the URL hash.
function show(tab) {
  $$('#tabs button').forEach(b => b.classList.toggle('on', b.dataset.tab === tab));
  $$('.tab').forEach(s => s.classList.toggle('on', s.id === tab));
  if (tab === 'leaderboard') loadLeaderboard();
  if (tab === 'results') loadResults();
  if (tab === 'paper') loadPaper();
  if (tab === 'backtest') loadParams();
  if (tab === 'live' && STATE?.jobs.some(j => j.running && j.spec.kind === 'live')) $('#dash').src = 'http://127.0.0.1:8088/';
  history.replaceState(null, '', '#' + tab);
}
$$('#tabs button').forEach(b => b.onclick = () => show(b.dataset.tab));
window.addEventListener('hashchange', () => show(location.hash.slice(1) || 'overview'));

// A job: stream its output into a <pre>, resolve with its final view. Split from starting one, because
// a saved set is already started by the server and only needs the same stream.
function watchJob(job, logEl, statusEl) {
  return new Promise(resolve => {
    if (logEl) logEl.textContent = '$ lobiq ' + job.args.join(' ') + '\n';
    setState(statusEl, 'running', 'Running job #' + job.id + '...');
    const es = new EventSource('/api/jobs/' + job.id + '/stream');
    es.addEventListener('line', e => {
      if (!logEl) return;
      logEl.textContent += JSON.parse(e.data) + '\n';
      logEl.scrollTop = logEl.scrollHeight;
    });
    es.addEventListener('done', e => {
      es.close();
      const v = JSON.parse(e.data);
      api('/api/jobs/' + v.id).then(full => {
        const text = logEl ? logEl.textContent : (full.lines || []).join('\n');
        const took = fmt(v.ended - v.started, 1) + ' s.';
        if (v.rc === 0) setState(statusEl, 'ok', 'Job #' + v.id + ' finished in ' + took);
        else setState(statusEl, 'error', 'Job #' + v.id + ' failed (exit ' + v.rc + ') in ' + took, text);
        refresh();
        resolve(full);
      }, err => { toast(err.message, true); resolve(null); });
    });
    refresh();
  });
}
function runJob(spec, logEl, statusEl) {
  setState(statusEl, 'loading', 'Starting job...');
  return api('/api/jobs', spec).then(job => watchJob(job, logEl, statusEl))
    .catch(e => { setState(statusEl, 'error', e.message); toast(e.message, true); });
}

// Two finished runs side by side (row 6). /api/compare sends null for a field a run never recorded and
// names it in not_recorded; the page shows a dash there and never fills the gap with a guess.
const PICK = new Set();
const dash = v => v == null || v === '' ? '<span class="muted">–</span>' : esc(v);
function compareRow(name, a, b, differ) {
  return `<tr${differ ? ' class="diff"' : ''}><td>${differ ? '≠ ' : ''}${esc(name)}</td><td>${dash(a)}</td><td>${dash(b)}</td></tr>`;
}
function renderCompare(c) {
  const [a, b] = c.runs;
  const el = $('#job-compare');
  const head = `<thead><tr><th></th><th>${esc(a.label)}</th><th>${esc(b.label)}</th></tr></thead>`;
  const body = rows => rows.length ? rows.join('') : '<tr><td colspan="3" class="muted">–</td></tr>';
  const sec = (title, rows) => `<h3>${esc(title)}</h3><div class="scroll"><table>${head}<tbody>${body(rows)}</tbody></table></div>`;
  const throughput = r => r.throughput
    ? `${fmt(r.throughput.per_s, 3)} events/s (${r.throughput.events.toLocaleString()} events / ${fmt(r.elapsed_s, 3)} s)`
    : null;
  const missing = [];
  for (const r of [a, b]) for (const [field, why] of Object.entries(r.not_recorded || {}))
    missing.push(`${r.label}: ${field} not recorded (${why})`);
  el.hidden = false;
  el.innerHTML = `<h2>Two runs side by side</h2>
    ${sec('Run', [compareRow('command', a.command, b.command, false), compareRow('throughput', throughput(a), throughput(b), false)])}
    ${sec('Parameters', c.params.map(p => compareRow(p.name, p.a, p.b, p.differ)))}
    ${sec('Totals, as the report wrote them', c.totals.map(t => compareRow(t.name, t.a, t.b, t.differ)))}
    ${missing.length ? `<p class="muted">${missing.map(esc).join('; ')}.</p>` : ''}`;
  reveal(el);
}
$('#job-compare').onclick = async () => {
  const ids = [...PICK];
  if (ids.length !== 2) return toast('Tick exactly two finished runs to compare');
  try { renderCompare(await api('/api/compare?' + new URLSearchParams({a: ids[0], b: ids[1]}))); }
  catch (e) { toast(e.message, true); }
};

// Row 9: one finished run as a zip. The server names the file and sends the digest of the bytes it
// built; the page downloads those same bytes and shows that digest, so the file can be checked later.
async function exportBundle(id, btn) {
  btn.disabled = true;
  try {
    const r = await fetch('/api/bundle/' + id);
    if (!r.ok) throw new Error((await r.json().catch(() => ({}))).error || r.statusText);
    const digest = r.headers.get('X-Bundle-Digest') || '';
    const name = (r.headers.get('Content-Disposition') || '').match(/filename="([^"]+)"/)?.[1] || 'run-' + id + '-bundle.zip';
    const blob = await r.blob();
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = name;
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
    const el = $('#bundle-status');
    if (el) el.innerHTML = 'Exported <code>' + esc(name) + '</code> (' + bytes(blob.size) + '), sha256 <code>' + esc(digest) + '</code>';
  } catch (e) {
    toast(e.message, true);
  } finally {
    btn.disabled = false;
  }
}

// Overview, days, runs, jobs.
let STATE = null;
async function refresh() {
  STATE = await api('/api/state');
  const s = STATE;
  const warn = $('#warn');
  warn.hidden = !SNAP;
  warn.innerHTML = 'Read-only snapshot of the demo reports, built by CI on synthetic days: the Analysis, Prediction and Order book tabs show runs made then (symbol QRSIM). Run <code>lobiq studio</code> locally to run backtests, replays, every tool on your data and live paper trading.';
  if (SNAP) for (const f of ['#book-form', '#mk-form']) if (!$(f).symbol.value) $(f).symbol.value = 'QRSIM';
  $('#setup').hidden = SNAP || !!s.bin;
  const running = s.jobs.filter(j => j.running).length;
  $('#running').hidden = !running;
  $('#running').textContent = running;
  const best = s.runs.map(r => parseFloat(r.summary.ledger_pnl_usd)).filter(x => !Number.isNaN(x));
  $('#cards').innerHTML = [
    ['Nasdaq days', s.days.length], ['Symbol-days', s.days.reduce((a, d) => a + d.symbols, 0).toLocaleString()],
    ['Live paper runs', s.runs.length], ['Paper PnL, all runs', best.length ? fmt(best.reduce((a, b) => a + b, 0)) + ' USD' : '–'],
    ['Jobs running', running], ['Data', s.data],
  ].map(([k, v]) => `<div class="card"><div class="k">${esc(k)}</div><div class="v">${esc(v)}</div></div>`).join('');
  $('#days tbody').innerHTML = s.days.map(d => `<tr><td>${d.day}</td><td>${d.date}</td><td class="n">${d.symbols.toLocaleString()}</td>
    <td class="n">${bytes(d.bytes)}</td><td><button class="link" data-replay="${d.day}">replay</button></td></tr>`).join('')
    || '<tr><td colspan="5">' + LobiqUI.stateHtml('empty', 'No stores yet. Download a day or run the demos.') + '</td></tr>';
  $$('[data-replay]').forEach(b => b.onclick = () => { show('analysis'); $('#an-form [name=kind]').value = 'replay'; syncAnalysis(); $('#an-form [name=day]').value = b.dataset.replay; $('#an-form').requestSubmit(); });
  const opts = s.days.map(d => `<option value="${d.day}">${d.date} (${d.day}, ${d.symbols} symbols)</option>`).join('');
  $$('select[name=day]').forEach(sel => { const v = sel.value; sel.innerHTML = opts; if (v) sel.value = v; });
  $('#runs tbody').innerHTML = s.runs.map(r => `<tr><td>${esc(r.run)}</td><td>${esc(r.status)}</td>
    <td class="n ${sign(parseFloat(r.summary.ledger_pnl_usd))}">${esc(r.summary.ledger_pnl_usd ?? '–')}</td><td class="n">${esc(r.summary.orders ?? '–')}</td>
    <td>${r.report ? `<button class="link" data-report="${r.report}">report</button>` : `<button class="link" data-review="${esc(r.run)}">review</button>`}
    ${r.status === 'running or stopped' ? `<button class="link danger" data-kill="${esc(r.run)}">kill</button>` : ''}</td></tr>`).join('')
    || '<tr><td colspan="5">' + LobiqUI.stateHtml('empty', 'No live runs yet.') + '</td></tr>';
  $$('[data-review]').forEach(b => b.onclick = () => runJob({kind: 'review', run: b.dataset.review}, $('#job-log')).then(() => show('jobs')));
  $$('[data-kill]').forEach(b => b.onclick = () => confirm('Trip the kill switch for run ' + b.dataset.kill + '? Every paper order is cancelled.') &&
    api('/api/kill', {run: b.dataset.kill}).then(() => toast('Kill switch set'), e => toast(e.message, true)));
  const row = j => `<tr><td><input type="checkbox" data-pick="${j.id}" ${PICK.has(j.id) ? 'checked' : ''} aria-label="pick run ${j.id} for comparison"></td><td>${j.id}</td><td><code>lobiq ${esc(j.args.join(' '))}</code></td>
    <td class="${j.running ? '' : j.rc === 0 ? 'pos' : 'neg'}">${j.running ? 'running' : j.rc === 0 ? 'ok' : 'exit ' + j.rc}</td>
    <td class="n">${fmt(((j.ended || Date.now() / 1000) - j.started), 1)} s</td>
    <td>${j.report ? `<button class="link" data-report="${j.report}/report.html">report</button> ` : ''}<button class="link" data-log="${j.id}">log</button>
    ${!j.running ? `<button class="link" data-bundle="${j.id}">export</button> ` : ''}${j.running ? `<button class="link danger" data-cancel="${j.id}">stop</button>` : ''}</td></tr>`;
  $('#jobtable tbody').innerHTML = s.jobs.map(row).join('') || '<tr><td colspan="6">' + LobiqUI.stateHtml('empty', 'No jobs yet.') + '</td></tr>';
  $('#recent').innerHTML = s.jobs.slice(0, 6).map(j => `<li><code>lobiq ${esc(j.args.join(' '))}</code> <span class="muted">${j.running ? 'running' : j.rc === 0 ? 'ok' : 'failed'}</span></li>`).join('') || '<li>' + LobiqUI.stateHtml('empty', 'None.') + '</li>';
  $$('[data-log]').forEach(b => b.onclick = async () => { show('jobs'); $('#job-log').textContent = (await api('/api/jobs/' + b.dataset.log)).lines.join('\n'); });
  $$('[data-cancel]').forEach(b => b.onclick = () => api(`/api/jobs/${b.dataset.cancel}/cancel`, {}).then(refresh));
  $$('[data-bundle]').forEach(b => b.onclick = () => exportBundle(b.dataset.bundle, b));
  $$('[data-pick]').forEach(c => { c.onclick = e => e.stopPropagation(); c.onchange = () => c.checked ? PICK.add(+c.dataset.pick) : PICK.delete(+c.dataset.pick); });
  LobiqTables.enhanceAll();
}

$('#get-form').onsubmit = e => { e.preventDefault(); runJob({kind: 'get', days: e.target.days.value.trim()}, $('#job-log')); show('jobs'); };
$('#demo').onclick = () => { runJob({kind: 'demo'}, $('#job-log')).then(() => toast('Demos finished: see the leaderboard')); show('jobs'); };

// Strategies, quote models, venues and recordings, from the tools or (before a build) the catalog.
let CAT = null;
const paramInputs = (el, keys) => el.innerHTML = Object.entries(keys).map(([k, v]) =>
  `<label>${esc(k)} <input name="${esc(k)}" value="${esc(v)}" data-default="${esc(v)}" inputmode="decimal"></label>`).join('')
  || '<p class="muted">No parameters.</p>';
// Only keys changed from their default go on the command line, so the tool's own defaults stay authoritative.
const changed = el => $$('input', el).filter(i => i.value.trim() !== i.dataset.default && i.value.trim() !== '')
  .map(i => `${i.name}=${i.value.trim()}`);
async function loadCatalog() {
  CAT = await api('/api/catalog').catch(() => null);
  if (!CAT) return;
  const opt = e => `<option value="${esc(e.name)}"${e.available ? '' : ' data-off="1"'}>${esc(e.name)}${e.available ? '' : ' (not built)'}</option>`;
  const bs = $('#bt-form [name=strategy]');
  bs.innerHTML = CAT.strategies.map(opt).join('');
  bs.onchange = () => {
    const e = CAT.strategies.find(x => x.name === bs.value) || {keys: {}, help: ''};
    $('#strat-help').textContent = e.help;
    $('#arg-label').hidden = !bs.value.endsWith(':');
    paramInputs($('#bt-params'), e.keys);
  };
  bs.value = CAT.strategies.some(x => x.name === 'microprice') ? 'microprice' : bs.value;
  bs.onchange();
  $('#bt-form [name=venue]').innerHTML = CAT.venues.map((v, i) => `<option value="${i}">${esc(v.name)}</option>`).join('');
  for (const sel of $$('select[name=quoter]')) {
    sel.innerHTML = CAT.quoters.map(opt).join('');
    sel.onchange = () => { const q = CAT.quoters.find(x => x.name === sel.value); if (sel.form.id === 'paper-form') $('#quoter-help').textContent = q?.help || ''; };
    sel.onchange();
  }
  paramInputs($('#paper-params'), CAT.maker_keys);
  $('#paper-form [name=recording]').innerHTML = CAT.recordings.map(r => `<option value="${esc(r.id)}">${esc(r.label)}</option>`).join('')
    || '<option value="">No recordings: the bundled sample is missing</option>';
}

// The exact spec the run form would send, shared by Run and Save so a set and a typed run cannot drift.
const btSpec = f => {
  let strategy = f.strategy.value;
  if (strategy.endsWith(':')) strategy += f.arg.value.trim();
  const venue = Object.entries(CAT?.venues[+f.venue.value]?.params || {}).map(([k, v]) => `${k}=${v}`);
  return {kind: 'backtest', day: f.day.value, symbols: f.symbols.value.trim().toUpperCase(), strategy,
    params: [...venue, ...changed($('#bt-params')), ...lines(f.extra.value)], sweeps: lines(f.sweeps.value)};
};

$('#bt-form').onsubmit = async e => {
  e.preventDefault();
  $('#bt-result').innerHTML = '';
  const job = await runJob(btSpec(e.target), $('#bt-log'), $('#bt-status'));
  if (!job?.report) return;
  const lb = await api('/api/leaderboard');
  const mine = lb.filter(r => r.group === job.report || r.path === job.report);
  $('#bt-result').innerHTML = `<p><button class="link" data-report="${job.report}/report.html">Open HTML report</button></p><div class="scroll">${table(mine.sort((a, b) => b.dsr - a.dsr))}</div>`;
  bindRows($('#bt-result'), mine);
  LobiqTables.enhanceAll($('#bt-result'));
};

// Saved parameter sets (row 8): a name plus the exact argv a run would get, under $LOBIQ_DATA.
const setDate = t => new Date(t * 1000).toLocaleString();
async function loadParams() {
  const el = $('#params-list');
  if (SNAP) { el.innerHTML = LobiqUI.stateHtml('empty', 'Read-only snapshot: saved sets live in $LOBIQ_DATA.'); return; }
  let sets;
  try { sets = await api('/api/params'); } catch (e) { el.innerHTML = LobiqUI.stateHtml('error', e.message); return; }
  el.innerHTML = sets.length ? `<table><thead><tr><th>Name</th><th>Saved</th><th>Command</th><th></th></tr></thead><tbody>
    ${sets.map(s => `<tr><td>${esc(s.name)}</td><td class="muted">${esc(setDate(s.created))}</td>
      <td><code>lobiq ${esc(s.args.join(' '))}</code></td>
      <td><button class="link" data-set-run="${esc(s.id)}">Run</button><button class="link danger" data-set-del="${esc(s.id)}">Delete</button></td></tr>`).join('')}
    </tbody></table>` : LobiqUI.stateHtml('empty', 'No saved sets yet. Fill the form and save it above.');
  $$('[data-set-run]', el).forEach(b => b.onclick = () => {
    b.disabled = true;
    api('/api/params/' + encodeURIComponent(b.dataset.setRun) + '/run', {})
      .then(job => watchJob(job, $('#bt-log'), $('#bt-status')))
      .catch(e => toast(e.message, true))
      .finally(() => { b.disabled = false; });
  });
  $$('[data-set-del]', el).forEach(b => b.onclick = () => {
    if (!confirm('Delete the saved set ' + b.dataset.setDel + '?')) return;
    api('/api/params/' + encodeURIComponent(b.dataset.setDel) + '/delete', {})
      .then(loadParams, e => toast(e.message, true));
  });
}
const putSet = (name, overwrite) => api('/api/params', {name, spec: btSpec($('#bt-form')), overwrite});
$('#set-save').onclick = async () => {
  const name = $('#set-name').value.trim();
  if (!name) return toast('Name the set first', true);
  try {
    await putSet(name, false);
    toast('Saved set ' + name);
    $('#set-name').value = '';
    await loadParams();
  } catch (e) {
    if (!/already exists/.test(e.message) || !confirm(e.message + ' Replace it?')) return toast(e.message, true);
    try { await putSet(name, true); toast('Replaced set ' + name); await loadParams(); }
    catch (err) { toast(err.message, true); }
  }
};

// Leaderboard.
const COLS = [
  // A model's path (alpha:/data/reports/alpha-models/X.alpha) shows as its file name.
  ['strategy', 'Strategy', r => esc((r.strategy ?? '?').replace(/:.*[\\/]/, ':'))], ['symbol', 'Symbol', r => esc(r.symbol ?? '?')],
  ['label', 'Run', r => esc(r.label)],
  ['total', 'PnL USD', r => `<span class="${sign(+r.summary.total_usd)}">${fmt(+r.summary.total_usd)}</span>`, r => +r.summary.total_usd],
  ['sharpe_annual', 'Sharpe (ann.)', r => fmt(r.sharpe_annual)], ['psr', 'PSR', r => fmt(r.psr, 3)],
  ['dsr', 'DSR', r => `<span class="${r.dsr > 0.95 ? 'pos' : r.dsr < 0.5 ? 'neg' : ''}">${fmt(r.dsr, 3)}</span>`],
  ['trials', 'Trials', r => r.trials],
  ['mcs_p', 'MCS p', r => r.summary.mcs_p ? fmt(+r.summary.mcs_p, 3) : '–', r => +(r.summary.mcs_p ?? -1)],
  ['max_drawdown_usd', 'Max DD USD', r => fmt(r.max_drawdown_usd)], ['hit_rate', 'Hit rate', r => fmt(r.hit_rate * 100, 1) + '%', r => r.hit_rate],
  ['fills', 'Fills', r => (+r.summary.fills).toLocaleString(), r => +r.summary.fills],
  ['maker_share', 'Maker %', r => fmt(r.maker_share * 100, 0), r => r.maker_share],
  ['fees', 'Fees net USD', r => fmt(+r.summary.fees_usd), r => +r.summary.fees_usd],
];
let LB = [], SORT = ['dsr', -1], SHOWN = [];
const SEL = new Set();
function table(rows, pick) {
  if (!rows.length) return LobiqUI.stateHtml('empty', 'No reports yet. Run a backtest or the demos.');
  return `<table class="lb"><thead><tr>${pick ? '<th></th>' : ''}${COLS.map(([k, h]) => `<th data-k="${k}" class="${k === SORT[0] ? 'sorted' : ''}">${h}</th>`).join('')}</tr></thead>
    <tbody>${rows.map((r, i) => `<tr data-i="${i}" class="click">${pick ? `<td><input type="checkbox" data-sel="${esc(r.path)}" ${SEL.has(r.path) ? 'checked' : ''} aria-label="select for comparison"></td>` : ''}${COLS.map(([, , f]) => `<td>${f(r)}</td>`).join('')}</tr>`).join('')}</tbody></table>`;
}
function bindRows(el, rows) { $$('tr[data-i]', el).forEach(tr => tr.onclick = () => detail(rows[+tr.dataset.i])); }
async function loadLeaderboard() {
  LB = await api('/api/leaderboard');
  drawLeaderboard();
}
function drawLeaderboard() {
  let rows = LB;
  if ($('#lb-best').checked) {
    const best = {};
    for (const r of rows) if (!best[r.group] || +r.summary.total_usd > +best[r.group].summary.total_usd) best[r.group] = r;
    rows = Object.values(best);
  }
  const col = COLS.find(c => c[0] === SORT[0]);
  const key = col[3] || (r => r[SORT[0]]);
  rows = [...rows].sort((a, b) => ((key(b) ?? -Infinity) > (key(a) ?? -Infinity) ? 1 : -1) * -SORT[1]);
  const wrap = $('#lb-wrap');
  SHOWN = rows;
  wrap.innerHTML = table(rows, true);
  $$('[data-sel]', wrap).forEach(c => { c.onclick = e => e.stopPropagation(); c.onchange = () => c.checked ? SEL.add(c.dataset.sel) : SEL.delete(c.dataset.sel); });
  $$('th[data-k]', wrap).forEach(th => th.onclick = () => { SORT = [th.dataset.k, SORT[0] === th.dataset.k ? -SORT[1] : -1]; drawLeaderboard(); });
  bindRows(wrap, rows);
  LobiqTables.enhance(wrap.querySelector('table'));
}
$('#lb-best').onchange = drawLeaderboard;

$('#lb-compare').onclick = () => {
  const runs = LB.filter(r => SEL.has(r.path) && r.curve?.length).slice(0, PALETTE.length);
  const el = $('#compare');
  if (runs.length < 2) return toast('Tick at least two runs to compare');
  const series = runs.map((r, k) => ({name: `${r.strategy} / ${r.symbol} / ${r.label}`, color: palette(k),
    pts: [0, ...r.curve].map((v, i) => [i, v])}));
  el.hidden = false;
  el.innerHTML = `<h2>Cumulative PnL by minute</h2>${chart({label: 'PnL curves compared', series,
    yfmt: v => fmt(v) + ' USD', xfmt: v => fmt(v, 0) + ' min'})}
    <ul class="plain legend">${runs.map((r, k) => `<li><i style="background:${palette(k)}"></i>${esc(r.strategy)} / ${esc(r.symbol)} / ${esc(r.label)}:
    ${fmt(+r.summary.total_usd)} USD, Sharpe ${fmt(r.sharpe_annual)}, DSR ${fmt(r.dsr, 3)}</li>`).join('')}</ul>`;
  reveal(el);
};
$('#lb-csv').onclick = () => {
  const keys = ['strategy', 'symbol', 'label', 'path', 'sharpe_annual', 'psr', 'dsr', 'trials', 'max_drawdown_usd', 'longest_underwater_min',
    'profit_factor', 'hit_rate', 'skew', 'kurtosis', 'maker_share', 'captured_spread'];
  const skeys = [...new Set(SHOWN.flatMap(r => Object.keys(r.summary)))];
  const q = v => { const s = String(v ?? ''); return /[",\n]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s; };
  const csv = [[...keys, ...skeys].join(','), ...SHOWN.map(r => [...keys.map(k => q(r[k])), ...skeys.map(k => q(r.summary[k]))].join(','))].join('\n');
  const a = Object.assign(document.createElement('a'), {href: URL.createObjectURL(new Blob([csv], {type: 'text/csv'})), download: 'leaderboard.csv'});
  a.click();
  URL.revokeObjectURL(a.href);
};

// Equity curve and drawdown, through the shared chart component.
function curve(cum) {
  if (!cum.length) return '<p class="muted">No minute PnL in this report.</p>';
  const pts = [0, ...cum], upper = [], lower = [];
  let peak = 0;
  pts.forEach((v, i) => { peak = Math.max(peak, v); upper.push([i, peak]); lower.push([i, v]); });
  return chart({W: 760, H: 220, pad: 44, label: 'cumulative PnL by minute',
    series: [{name: 'cumulative PnL', pts: pts.map((v, i) => [i, v]), color: palette(0)}],
    areas: [{upper, lower, cls: 'dd'}], yfmt: v => fmt(v) + ' USD', xfmt: v => fmt(v, 0) + ' min'})
    + '<p class="muted">Cumulative PnL by minute; shaded: drawdown from the running peak.</p>';
}
async function detail(r) {
  const full = await api('/api/report?path=' + encodeURIComponent(r.path));
  Object.assign(full, {dsr: r.dsr, trials: r.trials, sharpe_hurdle_minute: r.sharpe_hurdle_minute});
  const s = full.summary;
  const card = (k, v, c = '') => `<div class="card"><div class="k">${k}</div><div class="v ${c}">${v}</div></div>`;
  const el = $('#detail');
  el.hidden = false;
  el.innerHTML = `<div class="row between"><h2>${esc(full.strategy)} on ${esc(full.symbol)} · ${esc(full.label)}</h2>
    <button class="link" data-report="${full.path}/report.html">HTML report</button></div>
    <div class="cards">${card('PnL', fmt(+s.total_usd) + ' USD', sign(+s.total_usd))}${card('Spread captured', fmt(+s.spread_usd))}
    ${card('Inventory PnL', fmt(+s.inventory_usd))}${card('Fees net of rebates', fmt(+s.fees_usd))}${card('Adverse selection', fmt(+s.adverse_usd))}
    ${card('Sharpe, annualised', fmt(full.sharpe_annual))}${card('PSR (SR&gt;0)', fmt(full.psr, 3))}
    ${card(`DSR, ${full.trials} trial${full.trials > 1 ? 's' : ''}`, fmt(full.dsr, 3))}${card('Max drawdown', fmt(full.max_drawdown_usd) + ' USD')}
    ${card('Longest underwater', full.longest_underwater_min + ' min')}${card('Profit factor', fmt(full.profit_factor))}
    ${card('Hit rate (minutes)', fmt(full.hit_rate * 100, 1) + '%')}${card('Skew / kurtosis', fmt(full.skew) + ' / ' + fmt(full.kurtosis))}
    ${card('Fills', (+s.fills).toLocaleString())}${card('Maker share', fmt(full.maker_share * 100, 0) + '%')}
    ${card('Captured spread / sh', fmt(full.captured_spread, 4))}${card('Max |inventory|', (+s.max_abs_inventory).toLocaleString())}
    ${card('Diverted shares', (+s.diverted_shares).toLocaleString())}
    ${card('PnL 95% interval', fmt(full.pnl_ci_low) + ' to ' + fmt(full.pnl_ci_high))}${card('P(losing day), bootstrap', fmt(full.p_loss * 100, 1) + '%')}</div>
    ${curve(full.curve)}<p class="muted">Interval and loss probability: circular block bootstrap of the minute PnL (2,000 resamples, blocks of about T<sup>1/3</sup> minutes).</p>`;
  reveal(el);
}

// Order book ladder.
let PLAY = null;
const shift = (t, ds) => {
  const [h, m, s] = t.split(':'), sec = Math.max(0, +h * 3600 + +m * 60 + parseFloat(s) + ds);
  const p = n => String(Math.floor(n)).padStart(2, '0');
  return `${p(sec / 3600)}:${p(sec / 60 % 60)}:${p(sec % 60)}`;
};
async function loadBook() {
  const f = $('#book-form');
  try {
    const b = await api('/api/book?' + new URLSearchParams({day: f.day.value, symbol: f.symbol.value.trim().toUpperCase(), time: f.time.value, levels: f.levels.value}));
    $('#book-title').textContent = `${f.symbol.value.toUpperCase()} at ${f.time.value}`;
    $('#book-header').textContent = b.header;
    const max = Math.max(1, ...b.asks.map(l => l.shares), ...b.bids.map(l => l.shares));
    const row = (l, side) => `<div class="lvl ${side}"><span class="px">${l.price.toFixed(4)}</span>
      <span class="bar"><i style="width:${(l.shares / max * 100).toFixed(1)}%"></i></span><span class="q">${l.shares.toLocaleString()}</span></div>`;
    $('#ladder').innerHTML = [...b.asks].reverse().map(l => row(l, 'ask')).join('') + '<div class="mid"></div>' + b.bids.map(l => row(l, 'bid')).join('');
    const ba = b.asks[0]?.price, bb = b.bids[0]?.price, qa = b.asks[0]?.shares, qb = b.bids[0]?.shares;
    const card = (k, v) => `<div class="card"><div class="k">${k}</div><div class="v">${v}</div></div>`;
    const micro = ba && bb ? (ba * qb + bb * qa) / (qa + qb) : null;
    const depth = side => side.reduce((a, l) => a + l.shares, 0);
    const imb = (depth(b.bids) - depth(b.asks)) / (depth(b.bids) + depth(b.asks) || 1);
    $('#book-stats').innerHTML = ba && bb ? card('Mid', fmt((ba + bb) / 2, 4)) + card('Spread', fmt(ba - bb, 4)) +
      card('Micro-price (L1)', fmt(micro, 4)) + card('Depth imbalance', fmt(imb, 3)) : card('Book', 'one-sided or empty');
  } catch (e) { setState($('#ladder'), 'error', e.message); toast(e.message, true); stopPlay(); }
}
const stopPlay = () => { clearInterval(PLAY); PLAY = null; $('#book-play').textContent = 'Play'; };
$('#book-form').onsubmit = e => { e.preventDefault(); loadBook(); };
$('#book-prev').onclick = () => { $('#book-form').time.value = shift($('#book-form').time.value, -1); loadBook(); };
$('#book-next').onclick = () => { $('#book-form').time.value = shift($('#book-form').time.value, 1); loadBook(); };
$('#book-play').onclick = () => {
  if (PLAY) return stopPlay();
  $('#book-play').textContent = 'Pause';
  PLAY = setInterval(() => $('#book-next').onclick(), 1000);
};

// Analysis tools print Markdown; viz.js turns it into tables and the charts that read them.
const markdown = src => vizRender(src);

// Report HTML is served by the studio and shown in a sandboxed frame, not opened from a disk path.
function showReport(path) {
  if (SNAP) return window.open(path, '_blank');
  const el = $('#report-view');
  el.hidden = false;
  el.innerHTML = `<div class="row between"><h2>HTML report</h2><button type="button" class="link" id="report-close">Close</button></div>
    <iframe title="HTML report" sandbox src="/api/reportpage?path=${encodeURIComponent(path)}"></iframe>`;
  $('#report-close').onclick = () => { el.hidden = true; el.innerHTML = ''; };
  el.scrollIntoView({block: 'start', behavior: 'smooth'});
}
document.addEventListener('click', e => {
  const b = e.target.closest && e.target.closest('[data-report]');
  if (b) showReport(b.dataset.report);
});

// docs/results, rendered server-side from the repository's markdown.
let RESULT_SHOWN = false;
async function loadResults() {
  const list = await api('/api/results').catch(() => []);
  $('#results-list').innerHTML = list.length ? list.map(d => `<li><button class="link" data-result="${esc(d.name)}">${esc(d.title || d.name)}</button>
    <div class="muted">${esc(d.summary || '')}</div></li>`).join('')
    : LobiqUI.stateHtml('empty', 'No result documents.');
  if (list.length && !RESULT_SHOWN) { RESULT_SHOWN = true; openResult(list[0].name); }
}
async function openResult(name) {
  const el = $('#results-doc');
  el.innerHTML = LobiqUI.stateHtml('loading', 'Rendering ' + name + '...');
  try {
    let html;
    if (SNAP) {
      await api('/api/results');
      html = SNAPDATA.results_html?.[name];
    } else {
      const r = await fetch('/api/results/' + encodeURIComponent(name));
      if (!r.ok) throw new Error(r.statusText);
      html = await r.text();
    }
    el.innerHTML = html || LobiqUI.stateHtml('empty', 'Not in this snapshot.');
  } catch (e) {
    el.innerHTML = LobiqUI.stateHtml('error', e.message);
  }
}
document.addEventListener('click', e => {
  const b = e.target.closest && e.target.closest('[data-result]');
  if (b) openResult(b.dataset.result);
});

function syncAnalysis() {
  const k = $('#an-form [name=kind]').value;
  $$('#an-form [data-for]').forEach(l => l.hidden = !l.dataset.for.split(' ').includes(k));
  setState($('#an-status'), 'empty', 'Pick a tool.');
}
$('#an-form [name=kind]').onchange = syncAnalysis;
$('#an-form').onsubmit = async e => {
  e.preventDefault();
  const f = e.target, kind = f.kind.value;
  const spec = {kind, day: f.day.value.trim(), days: f.day.value.trim(), symbols: f.symbols.value.trim().toUpperCase(),
    pairs: f.pairs.value.trim().toUpperCase(), train: f.train.value.trim(), test: f.test.value.trim(),
    symbol: f.symbol.value.trim().toUpperCase(), right: f.right.value};
  for (const k of ['spot', 'strike', 'years', 'rate', 'yield', 'vol', 'chain', 'interval', 'window', 'states', 'horizon', 'generations'])
    spec[k] = f[k].value.trim();
  $('#an-out').innerHTML = '';
  const show = text => /^[#|]/m.test(text) ? markdown(text) : `<pre class="log">${esc(text)}</pre>`;
  // The published snapshot cannot run tools: it shows the run CI made of each one when it built the page.
  if (SNAP) {
    await api('/api/state');
    const d = SNAPDATA.demo?.analysis?.[kind];
    $('#an-status').innerHTML = d
      ? `Read-only snapshot: the run CI made when it built this page, on synthetic days and the bundled option chain (<code>${esc(d.command)}</code>); the inputs above are not used. Run <code>lobiq studio</code> locally to run it on your own data.`
      : 'Read-only snapshot: run <code>lobiq studio</code> locally to run this tool.';
    if (d) $('#an-out').innerHTML = show(d.text);
    return;
  }
  setState($('#an-status'), 'loading', 'Running ' + kind + '...');
  const job = await runJob(spec, null, $('#an-status'));
  if (job) $('#an-out').innerHTML = show(job.lines.join('\n'));
};

$('#live-form').onsubmit = e => {
  e.preventDefault();
  const f = e.target;
  runJob({kind: 'live', minutes: f.minutes.value, quoter: f.quoter.value, arb: f.arb.checked}, $('#job-log'));
  toast('Live run started; the dashboard opens below');
  setTimeout(() => $('#dash').src = 'http://127.0.0.1:8088/', 3000);
};

// Paper replay of a recorded live session.
const PAPER_KEYS = [['ledger_pnl_usd', 'PnL USD'], ['orders', 'Orders'], ['maker_fills', 'Maker fills'], ['taker_fills', 'Taker fills'],
  ['arb_windows', 'Arb windows'], ['arb_attempts', 'Arb attempts'], ['kill', 'Kill switch']];
const paperCards = s => `<div class="cards">${PAPER_KEYS.filter(([k]) => k in s).map(([k, h]) =>
  `<div class="card"><div class="k">${h}</div><div class="v ${k === 'ledger_pnl_usd' ? sign(parseFloat(s[k])) : ''}">${esc(s[k])}</div></div>`).join('')}</div>`;
async function loadPaper() {
  const list = await api('/api/paper').catch(() => []);
  $('#paper-list').innerHTML = list.length ? `<table><thead><tr><th>Replay</th>${PAPER_KEYS.map(([k, h]) => `<th class="${k === 'kill' ? '' : 'n'}">${h}</th>`).join('')}<th></th></tr></thead><tbody>
    ${list.map(r => `<tr><td>${esc(r.name)}</td>${PAPER_KEYS.map(([k]) => `<td class="${k === 'kill' ? '' : 'n '}${k === 'ledger_pnl_usd' ? sign(parseFloat(r.summary[k])) : ''}">${esc(r.summary[k] ?? '–')}</td>`).join('')}
    <td>${r.report ? `<button class="link" data-report="${r.report}">report</button>` : ''}</td></tr>`).join('')}</tbody></table>`
    : LobiqUI.stateHtml('empty', 'No paper replays yet.');
  LobiqTables.enhanceAll($('#paper-list'));
}
$('#paper-form').onsubmit = async e => {
  e.preventDefault();
  const f = e.target;
  $('#paper-result').innerHTML = '';
  const job = await runJob({kind: 'paper', recording: f.recording.value, quoter: f.quoter.value, arb: f.arb.checked,
    params: changed($('#paper-params'))}, $('#paper-log'), $('#paper-status'));
  if (!job) return;
  await loadPaper();
  const name = job.report?.split('/').filter(Boolean).at(-1);
  const mine = (await api('/api/paper').catch(() => [])).find(r => r.name === name);
  if (mine) $('#paper-result').innerHTML = paperCards(mine.summary) + `<p><button class="link" data-report="${mine.report}">Open the HTML report</button>: PnL over time, latency per stage, every arbitrage window.</p>`;
};

// Markov chain of the book: P(next move up) per state as a heat map and the state graph.
const upFill = p => p < 0 ? 'var(--code)'
  : `color-mix(in srgb, ${p >= 0.5 ? 'var(--bid)' : 'var(--neg-fill)'} ${Math.round(12 + 76 * Math.abs(p - 0.5) * 2)}%, var(--card))`;
const spreadName = (s, max) => s < max ? `${s} tick${s > 1 ? 's' : ''}` : `${s}+ ticks`;
function drawMarkov(m) {
  const B = m.buckets, S = m.max_spread, t = m.test;
  const edge = (t.hit_rate - t.baseline) * 100;
  $('#mk-cards').innerHTML = [['Afternoon mid moves', t.moves.toLocaleString()], ['Called right', fmt(t.hit_rate * 100, 1) + '%'],
    ['Always one direction', fmt(t.baseline * 100, 1) + '%'], ['Edge', `<span class="${sign(edge)}">${edge >= 0 ? '+' : ''}${fmt(edge, 1)} pts</span>`],
    ['Book events', m.events.toLocaleString()]]
    .map(([k, v]) => `<div class="card"><div class="k">${k}</div><div class="v">${v}</div></div>`).join('');
  const head = Array.from({length: B}, (_, k) => `<th>${fmt(k / B, 1)}-${fmt((k + 1) / B, 1)}</th>`).join('');
  const rows = Array.from({length: S}, (_, s) => `<tr><th>${spreadName(s + 1, S)}</th>${Array.from({length: B}, (_, k) => {
    const st = m.states[s * B + k];
    return `<td class="heat" style="background:${upFill(st.p_up)}" title="${st.up} up, ${st.down} down">
      ${st.p_up < 0 ? '–' : fmt(st.p_up, 2)}<small>${fmt(st.time_share * 100, 1)}% of time</small></td>`;
  }).join('')}</tr>`).join('');
  $('#mk-heat').innerHTML = `<div class="scroll"><table class="heatmap"><thead><tr><th>Spread \\ bid share</th>${head}</tr></thead>
    <tbody>${rows}</tbody></table></div><p class="muted">From the morning's moves. Above 0.50: the next move is more often up.</p>`;

  const W = 900, H = 120 * S + 40, cw = (W - 80) / B, maxShare = Math.max(...m.states.map(s => s.time_share), 1e-9);
  const pos = st => ({x: 60 + (st.id % B + 0.5) * cw, y: 50 + Math.floor(st.id / B) * 120});
  const rad = st => 5 + 24 * Math.sqrt(st.time_share / maxShare);
  const out = {};
  for (const [a, b, c] of m.transitions) (out[a] ??= []).push([b, c]);
  let arcs = '';
  for (const [a, list] of Object.entries(out)) {
    const total = list.reduce((x, [, c]) => x + c, 0);
    for (const [b, c] of list.sort((x, y) => y[1] - x[1]).slice(0, 2)) {
      const pr = c / total;
      if (pr < 0.1) continue;
      const p = pos(m.states[a]), q = pos(m.states[b]), ra = rad(m.states[a]), rb = rad(m.states[b]);
      const dx = q.x - p.x, dy = q.y - p.y, d = Math.hypot(dx, dy) || 1, ux = dx / d, uy = dy / d;
      // Bend each arc to one side so the two directions between a pair stay apart.
      const cx = (p.x + q.x) / 2 - uy * 22, cy = (p.y + q.y) / 2 + ux * 22;
      arcs += `<path d="M${p.x + ux * ra},${p.y + uy * ra} Q${cx},${cy} ${q.x - ux * (rb + 4)},${q.y - uy * (rb + 4)}"
        class="arc" stroke-width="${(1 + 5 * pr).toFixed(1)}" marker-end="url(#mk-arrow)"><title>${fmt(pr * 100, 0)}% of moves out</title></path>`;
    }
  }
  const nodes = m.states.map(st => { const p = pos(st); return `<circle cx="${p.x}" cy="${p.y}" r="${rad(st)}" style="fill:${upFill(st.p_up)}" class="node">
    <title>${spreadName(Math.floor(st.id / B) + 1, S)}, bid share ${fmt(st.imb_lo, 1)}-${fmt(st.imb_hi, 1)}: P(up) ${st.p_up < 0 ? 'unknown' : fmt(st.p_up, 2)}</title></circle>`; }).join('');
  const labels = Array.from({length: S}, (_, s) => `<text x="8" y="${54 + s * 120}" class="ax">${spreadName(s + 1, S)}</text>`).join('')
    + Array.from({length: B}, (_, k) => `<text x="${60 + (k + 0.5) * cw}" y="${H - 6}" class="ax" text-anchor="middle">bid share ${fmt(k / B, 1)}-${fmt((k + 1) / B, 1)}</text>`).join('');
  $('#mk-graph').innerHTML = frame({W, H, label: 'Markov chain state graph', body: `
    <defs><marker id="mk-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="5" markerHeight="5" orient="auto-start-reverse">
    <path d="M0,0 L10,5 L0,10 z" class="arrowhead"/></marker></defs>${arcs}${nodes}${labels}`});
}
$('#mk-form').onsubmit = async e => {
  e.preventDefault();
  const f = e.target;
  setState($('#mk-cards'), 'loading', 'Replaying the day...');
  try {
    drawMarkov(await api('/api/markov?' + new URLSearchParams({day: f.day.value, symbol: f.symbol.value.trim().toUpperCase(), buckets: f.buckets.value})));
  } catch (err) { setState($('#mk-cards'), 'error', err.message); toast(err.message, true); }
};

// Markowitz: mixes of the selected runs, risk against expected PnL. Weights are shares of capital
// (non-negative, summing to one); statistics are scaled from minutes to a day assuming independence.
$('#lb-frontier').onclick = () => {
  const runs = LB.filter(r => SEL.has(r.path) && r.curve?.length > 2).slice(0, 12);
  if (runs.length < 2) return toast('Tick at least two runs for a portfolio');
  const T = Math.min(...runs.map(r => r.curve.length)), n = runs.length;
  const steps = runs.map(r => r.curve.slice(0, T).map((v, i) => v - (i ? r.curve[i - 1] : 0)));
  const mu = steps.map(s => s.reduce((a, b) => a + b, 0) / T);
  const cov = mu.map((mi, i) => mu.map((mj, j) => steps[i].reduce((a, x, t) => a + (x - mi) * (steps[j][t] - mj), 0) / (T - 1)));
  const stat = w => {
    let m = 0, v = 0;
    for (let i = 0; i < n; ++i) { m += w[i] * mu[i]; for (let j = 0; j < n; ++j) v += w[i] * w[j] * cov[i][j]; }
    return {w, m: m * T, sd: Math.sqrt(Math.max(v, 0) * T)};
  };
  let seed = 1;
  const rnd = () => (seed = seed * 16807 % 2147483647) / 2147483647;
  const pts = [];
  for (let k = 0; k < 4000; ++k) {  // uniform over the simplex: normalised exponentials
    const e = runs.map(() => -Math.log(rnd()));
    const s = e.reduce((a, b) => a + b, 0);
    pts.push(stat(e.map(x => x / s)));
  }
  const singles = runs.map((_, i) => stat(runs.map((__, j) => +(i === j))));
  const all = pts.concat(singles);
  const minVar = all.reduce((a, b) => b.sd < a.sd ? b : a);
  const best = all.filter(p => p.sd > 0).reduce((a, b) => b.m / b.sd > a.m / a.sd ? b : a);
  const dots = pts.map(p => ({x: p.sd, y: p.m, r: 1.6, cls: 'cloud'}));
  const marks = singles.map((p, i) => ({x: p.sd, y: p.m, label: runs[i].label, cls: 'single', color: palette(i)}))
    .concat([{x: minVar.sd, y: minVar.m, label: 'least risk', cls: 'mark'},
      {x: best.sd, y: best.m, label: 'best Sharpe', cls: 'mark'}]);
  const weights = p => runs.map((r, i) => p.w[i] >= 0.005 ? `${esc(r.label)} ${fmt(p.w[i] * 100, 0)}%` : '').filter(Boolean).join(', ');
  const el = $('#frontier');
  el.hidden = false;
  el.innerHTML = `<h2>Portfolio frontier (Markowitz)</h2>
    <p class="muted">Every mix of the ${n} selected runs, as shares of capital. Up is more expected PnL per day, left is
      less day-to-day risk; the upper-left edge of the cloud is the efficient frontier. Mixing runs whose PnL does not move
      together cuts risk faster than it cuts return.</p>
    ${chart({W: 760, H: 320, pad: 56, label: 'Markowitz efficient frontier', dots, marks,
      xlab: 'risk: standard deviation of daily PnL (USD)', ylab: 'expected daily PnL (USD)', xfmt: fmt, yfmt: fmt})}
    <table><thead><tr><th>Portfolio</th><th class="n">Expected PnL / day</th><th class="n">Risk / day</th><th class="n">Sharpe (ann.)</th><th>Weights</th></tr></thead><tbody>
    ${[['Best Sharpe', best], ['Least risk', minVar]].map(([k, p]) => `<tr><td>${k}</td><td class="n">${fmt(p.m)}</td><td class="n">${fmt(p.sd)}</td>
      <td class="n">${fmt(p.m / p.sd * Math.sqrt(252))}</td><td>${weights(p)}</td></tr>`).join('')}</tbody></table>
    <p class="muted">${T} common minutes; means and covariances of minute PnL, scaled by ${T} for a day. In-sample: the same
      warning as any sweep applies.</p>`;
  reveal(el);
};

// Models tab: closed-form models from models.js, redrawn on every input.
const short = v => Math.abs(v) >= 1e4 ? v.toExponential(1) : fmt(v, Math.abs(v) < 10 ? 2 : 0);
function plot({series = [], dots = [], xlab = '', ylab = '', W = 520, H = 230}) {
  return chart({W, H, pad: 46, label: `${ylab || 'value'} by ${xlab || 'x'}`, legend: true,
    series: series.map((s, i) => ({name: s.label, pts: s.pts, color: palette(i), dash: !!s.dash})),
    dots, xlab, ylab, xfmt: short, yfmt: short});
}
const cards = (el, kv) => $('.out', el).innerHTML = kv.map(([k, v]) => `<div class="card"><div class="k">${k}</div><div class="v">${v}</div></div>`).join('');
const num = (f, n) => parseFloat(f.elements[n].value);

const MODELS = {
  'm-kyle': f => {
    const sv = num(f, 'sv'), su = num(f, 'su'), k = LobiqModels.kyle(sv, su), p0 = 100;
    let s = 3;
    const g = () => { s = s * 16807 % 2147483647; const a = s / 2147483647; s = s * 16807 % 2147483647; return Math.sqrt(-2 * Math.log(a)) * Math.cos(2 * Math.PI * s / 2147483647); };
    const dots = Array.from({length: 300}, () => { const v = p0 + sv * g(), u = su * g(); return {x: v, y: p0 + k.lambda * (k.beta * (v - p0) + u)}; });
    const lo = p0 - 3 * sv, hi = p0 + 3 * sv;
    cards(f, [['Insider intensity &beta;', fmt(k.beta, 2) + ' sh per $'], ['Price impact &lambda;', fmt(k.lambda, 4) + ' $ per sh'],
      ['Insider profit', '$' + fmt(k.insiderProfit, 2)], ['Value revealed by price', '50%']]);
    $('.chart', f).innerHTML = plot({dots, series: [{pts: [[lo, lo], [hi, hi]], cls: 'l3', label: 'price = value'},
      {pts: [[lo, (lo + p0) / 2], [hi, (hi + p0) / 2]], cls: 'l1', label: 'E[price | value]: half the way'}], xlab: 'true value v', ylab: 'price p'});
  },
  'm-gm': f => {
    const vl = num(f, 'vl'), vh = num(f, 'vh'), d = num(f, 'delta'), mu = num(f, 'mu');
    const q = LobiqModels.gmQuotes(vl, vh, d, mu), path = LobiqModels.gmPath(vl, vh, d, mu, 120);
    const half = path.findIndex(p => p.spread < q.spread / 2);
    cards(f, [['Ask', fmt(q.ask)], ['Bid', fmt(q.bid)], ['Spread', fmt(q.spread)], ['Spread halves after', half < 0 ? '> 120 trades' : half + ' trades']]);
    $('.chart', f).innerHTML = plot({series: [{pts: path.map((p, i) => [i, p.ask]), cls: 'l2', label: 'ask'},
      {pts: path.map((p, i) => [i, p.bid]), cls: 'l1', label: 'bid'}, {pts: [[0, vh], [path.length - 1, vh]], cls: 'l3', label: 'true value'}],
      xlab: 'trade number', ylab: 'quote'});
  },
  'm-ac': f => {
    const a = ['X', 'T', 'N', 'sigma', 'eta', 'gamma', 'lambda'].map(n => num(f, n));
    const [X, T, N] = a, M = LobiqModels;
    const r = M.almgrenChriss(...a), twap = M.almgrenChriss(...a.slice(0, 6), 0);
    const lambdas = Array.from({length: 40}, (_, i) => 10 ** (-9 + i * 5 / 39));
    const fr = M.acFrontier(...a.slice(0, 6), lambdas);
    cards(f, [['Expected cost', '$' + fmt(r.cost, 0)], ['Risk (sd)', '$' + fmt(r.sd, 0)], ['Sold in first interval', fmt((X - r.holdings[1]) / X * 100, 1) + '%'],
      ['vs straight line', `$${fmt(twap.cost, 0)} cost, $${fmt(twap.sd, 0)} risk`]]);
    const t = j => j * T / N;
    $('.chart', f).innerHTML = plot({series: [{pts: r.holdings.map((x, j) => [t(j), x]), cls: 'l1', label: 'optimal'},
      {pts: twap.holdings.map((x, j) => [t(j), x]), cls: 'l3', label: 'straight line'}], xlab: 'days', ylab: 'shares held'});
    $('.chart2', f).innerHTML = plot({series: [{pts: fr.map(p => [p.sd, p.cost]), cls: 'l1', label: 'efficient frontier'}],
      dots: [{x: r.sd, y: r.cost, r: 5, cls: 'hit'}], xlab: 'risk: sd of proceeds ($)', ylab: 'expected cost ($)'});
  },
  'm-as': f => {
    const [s, g, sg, k, tl] = ['s', 'gamma', 'sigma', 'k', 'tl'].map(n => num(f, n));
    const at = q => LobiqModels.avellanedaStoikov(s, q, g, sg, k, tl, 0);
    const qs = Array.from({length: 21}, (_, i) => i - 10), z = at(0), l5 = at(5);
    cards(f, [['Spread', fmt(z.spread, 3)], ['Quotes, flat', `${fmt(z.bid, 3)} / ${fmt(z.ask, 3)}`],
      ['Quotes, long 5', `${fmt(l5.bid, 3)} / ${fmt(l5.ask, 3)}`], ['Shift per share held', fmt(g * sg * sg * tl, 3)]]);
    $('.chart', f).innerHTML = plot({series: [{pts: qs.map(q => [q, at(q).ask]), cls: 'l2', label: 'ask'},
      {pts: qs.map(q => [q, at(q).reservation]), cls: 'l3', label: 'reservation price'}, {pts: qs.map(q => [q, at(q).bid]), cls: 'l1', label: 'bid'}],
      xlab: 'inventory q (shares, lots)', ylab: 'price'});
  },
};
for (const [id, draw] of Object.entries(MODELS)) {
  const f = document.getElementById(id);
  f.onsubmit = e => e.preventDefault();
  f.oninput = () => { try { draw(f); } catch (err) { console.error(err); } };
  draw(f);
}

syncAnalysis();
refresh().then(loadCatalog).then(loadPaper).then(loadParams);
setInterval(() => { if (STATE?.jobs.some(j => j.running)) refresh(); }, 3000);
show(location.hash.slice(1) || (SNAP ? 'leaderboard' : 'overview'));
