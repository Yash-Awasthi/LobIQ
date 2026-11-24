// One table component for the studio: sortable headers, a sticky header (tables.css) and copy-as-CSV.
// The pure helpers are exported for node; enhance() only touches the DOM.
(() => {
  const NUM = /^[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?$/;

  function parseNumber(text) {
    const t = String(text ?? '').replace(/[,$%\s]/g, '');
    return NUM.test(t) ? parseFloat(t) : NaN;
  }

  function csvCell(v) {
    const s = String(v ?? '');
    return /[",\n]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s;
  }

  function toCSV(rows) {
    return rows.map(r => r.map(csvCell).join(',')).join('\n');
  }

  // Numbers compare as numbers, everything else as text; ties keep their order.
  function compare(a, b) {
    const x = parseNumber(a), y = parseNumber(b);
    if (!Number.isNaN(x) && !Number.isNaN(y)) return x - y;
    return String(a ?? '').localeCompare(String(b ?? ''), undefined, {numeric: true, sensitivity: 'base'});
  }

  const bodyRows = table => [...table.tBodies[0].rows].filter(r => !r.querySelector('td[colspan]'));
  const cellText = c => (c.dataset.v ?? c.textContent).trim();

  function csvOf(table) {
    const head = table.tHead ? [...table.tHead.rows[0].cells].map(c => c.textContent.trim()) : [];
    const rows = bodyRows(table).map(r => [...r.cells].map(cellText));
    return toCSV(head.length ? [head, ...rows] : rows);
  }

  function sortBy(table, idx, dir) {
    const body = table.tBodies[0], rows = bodyRows(table);
    rows.sort((a, b) => compare(cellText(a.cells[idx]), cellText(b.cells[idx])) * dir);
    rows.forEach(r => body.append(r));
  }

  function toggle(th) {
    const table = th.closest('table');
    const idx = [...th.parentElement.cells].indexOf(th);
    if (idx < 0) return;
    const dir = th.getAttribute('aria-sort') === 'ascending' ? -1 : 1;
    [...th.parentElement.cells].forEach(c => c.removeAttribute('aria-sort'));
    th.setAttribute('aria-sort', dir === 1 ? 'ascending' : 'descending');
    sortBy(table, idx, dir);
  }

  // Idempotent: a re-rendered table is a new node, so it gets a fresh toolbar.
  function enhance(table) {
    if (!table || table.dataset.enhanced || !table.tBodies.length) return;
    table.dataset.enhanced = '1';
    const tools = document.createElement('div');
    tools.className = 'table-tools';
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'link';
    btn.dataset.csv = '1';
    btn.textContent = 'Copy CSV';
    tools.append(btn);
    table.before(tools);
    // The leaderboard sorts through its own model; do not fight it.
    if (table.querySelector('th[data-k]')) return;
    [...table.tHead.rows[0].cells].forEach((th, i) => {
      if (!th.textContent.trim()) return;
      th.dataset.sortIdx = String(i);
      th.tabIndex = 0;
      th.setAttribute('role', 'button');
      th.setAttribute('aria-label', 'sort by ' + th.textContent.trim());
    });
  }

  function enhanceAll(root = document) {
    root.querySelectorAll('table').forEach(enhance);
  }

  if (typeof document !== 'undefined') document.addEventListener('click', e => {
    const copy = e.target.closest && e.target.closest('[data-csv]');
    if (copy) {
      const table = copy.parentElement.nextElementSibling;
      if (table && table.tagName === 'TABLE') {
        LobiqUI.copyText(csvOf(table)).then(ok => toast(ok ? 'Copied ' + bodyRows(table).length + ' rows as CSV' : 'Copy failed', !ok));
      }
      return;
    }
    const th = e.target.closest && e.target.closest('th[data-sort-idx]');
    if (th) toggle(th);
  });
  if (typeof document !== 'undefined') document.addEventListener('keydown', e => {
    if (e.key !== 'Enter' && e.key !== ' ') return;
    const th = e.target.closest && e.target.closest('th[data-sort-idx]');
    if (th) { e.preventDefault(); toggle(th); }
  });

  globalThis.LobiqTables = {parseNumber, csvCell, toCSV, compare, csvOf, sortBy, toggle, enhance, enhanceAll};
})();