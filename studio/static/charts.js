// One SVG chart component for the studio: a single x scale and a single y scale per chart, and a
// documented colour-blind-safe palette. Dependency-free and DOM-free, so Node can import it.
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c]));

// Okabe-Ito (2008) qualitative palette, the standard colour-blind-safe set. Black is left out
// because the dark theme's background is black, and yellow is kept last for the same reason.
export const PALETTE = Object.freeze(['#0072B2', '#D55E00', '#009E73', '#CC79A7', '#56B4E9', '#E69F00', '#F0E442']);
export const palette = i => PALETTE[((i % PALETTE.length) + PALETTE.length) % PALETTE.length];

// Map [lo, hi] onto [a, b]. Every series in a chart shares the returned function, so two series
// with the same value land on the same pixel; a descending range inverts y exactly once.
export function linearScale(lo, hi, a, b) {
  const span = (hi - lo) || 1;
  return v => a + (v - lo) / span * (b - a);
}

// The only place the studio app emits an <svg>: diagram bodies (graphs, custom marks) go here too.
export function frame({W = 760, H = 260, label = 'chart', body = ''} = {}) {
  return `<svg viewBox="0 0 ${W} ${H}" role="img" aria-label="${esc(label)}">${body}</svg>`;
}

// series: [{name, pts: [[x, y]], color, dash, width, opacity, dots, r}]
// dots/marks: {x, y, r, cls, label}; areas: {upper, lower, cls} with points in the same x/y units.
export function chart({
  series = [], areas = [], dots = [], marks = [], legend = false,
  xlab = '', ylab = '', label = 'chart', W = 760, H = 260, pad = 52,
  xfmt = v => String(+v.toFixed(2)), yfmt = v => String(+v.toFixed(2)),
} = {}) {
  const pts = [];
  const take = p => { if (Array.isArray(p) && Number.isFinite(p[0]) && Number.isFinite(p[1])) pts.push(p); };
  series.forEach(s => (s.pts || []).forEach(take));
  areas.forEach(a => { (a.upper || []).forEach(take); (a.lower || []).forEach(take); });
  dots.forEach(d => take([d.x, d.y]));
  marks.forEach(m => take([m.x, m.y]));
  if (!pts.length) return '';

  const x0 = Math.min(...pts.map(p => p[0])), x1 = Math.max(...pts.map(p => p[0]));
  let y0 = Math.min(...pts.map(p => p[1])), y1 = Math.max(...pts.map(p => p[1]));
  if (y0 === y1) { y0 -= 1; y1 += 1; }
  const L = pad, R = 14, T = 22, B = 40;
  const X = linearScale(x0, x1, L, W - R);
  const Y = linearScale(y0, y1, H - B, T);
  const n = v => +v.toFixed(1);
  const body = [];

  if (y0 <= 0 && y1 >= 0) body.push(`<line x1="${L}" x2="${W - R}" y1="${n(Y(0))}" y2="${n(Y(0))}" class="zero"/>`);

  for (const a of areas) {
    const up = (a.upper || []).filter(p => Number.isFinite(p[1])), lo = (a.lower || []).filter(p => Number.isFinite(p[1]));
    if (!up.length || !lo.length) continue;
    const d = up.map((p, i) => `${i ? 'L' : 'M'}${n(X(p[0]))},${n(Y(p[1]))}`).join('')
      + [...lo].reverse().map(p => `L${n(X(p[0]))},${n(Y(p[1]))}`).join('') + 'Z';
    body.push(`<path class="${a.cls || 'band'}" d="${d}"/>`);
  }

  series.forEach((s, i) => {
    const ok = (s.pts || []).filter(p => Number.isFinite(p[0]) && Number.isFinite(p[1]));
    if (!ok.length) return;
    const c = s.color || palette(i);
    if (s.dots) {
      body.push(ok.map(p => `<circle cx="${n(X(p[0]))}" cy="${n(Y(p[1]))}" r="${s.r || 2}" fill="${c}" opacity="${s.opacity ?? 0.55}"/>`).join(''));
      return;
    }
    const d = ok.map((p, k) => `${k ? 'L' : 'M'}${n(X(p[0]))},${n(Y(p[1]))}`).join('');
    body.push(`<path d="${d}" fill="none" stroke="${c}" stroke-width="${s.width || 1.8}"${s.dash ? ' stroke-dasharray="5 4"' : ''}/>`);
  });

  dots.forEach(d => body.push(`<circle cx="${n(X(d.x))}" cy="${n(Y(d.y))}" r="${d.r || 2}" class="${d.cls || 'dot'}"/>`));
  marks.forEach(m => body.push(`<circle cx="${n(X(m.x))}" cy="${n(Y(m.y))}" r="5" class="${m.cls || 'mark'}"${m.color ? ` style="fill:${m.color}"` : ''}/>`
    + `<text x="${n(X(m.x) + 8)}" y="${n(Y(m.y) - 6)}" class="ax">${esc(m.label)}</text>`));

  body.push(`<g data-x-axis>
    <text data-axis="x" x="${L}" y="${H - B + 16}" class="ax">${esc(xfmt(x0))}</text>
    <text data-axis="x" x="${W - R}" y="${H - B + 16}" class="ax" text-anchor="end">${esc(xfmt(x1))}</text>
    ${xlab ? `<text x="${(L + W - R) / 2}" y="${H - 4}" class="ax" text-anchor="middle">${esc(xlab)}</text>` : ''}
  </g>`);
  body.push(`<g data-y-axis>
    <text data-axis="y" x="${L - 6}" y="${n(Y(y1) + 4)}" class="ax" text-anchor="end">${esc(yfmt(y1))}</text>
    <text data-axis="y" x="${L - 6}" y="${n(Y(y0) + 4)}" class="ax" text-anchor="end">${esc(yfmt(y0))}</text>
    ${ylab ? `<text x="12" y="${H / 2}" class="ax" text-anchor="middle" transform="rotate(-90 12 ${H / 2})">${esc(ylab)}</text>` : ''}
  </g>`);

  if (legend) {
    body.push(series.map((s, i) => s.name
      ? `<text x="${W - 12}" y="${14 + 14 * i}" class="ax" text-anchor="end" style="fill:${s.color || palette(i)}">${esc(s.name)}</text>`
      : '').join(''));
  }

  return frame({W, H, label, body: body.join('')});
}
