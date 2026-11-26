// The studio's one SVG chart component: a single scale per axis, a documented colour-blind-safe
// palette, and no <svg outside it in the app. Run: node studio/test_charts.mjs
import assert from 'node:assert/strict';
import {readFileSync, readdirSync} from 'node:fs';
import {chart, frame, linearScale, PALETTE, palette} from './static/charts.js';

const dir = new URL('./static/', import.meta.url);
const read = f => readFileSync(new URL(f, dir), 'utf8');

// viz.js is the Markdown/model-page renderer: published pages load it without this module, so it
// keeps its own output. Every other studio module must go through charts.js.
const modules = readdirSync(dir).filter(f => f.endsWith('.js') && f !== 'viz.js');
assert.ok(modules.includes('charts.js'));
for (const f of modules) {
  if (f === 'charts.js') continue;
  assert.equal((read(f).match(/<svg/g) || []).length, 0, `${f} emits SVG directly`);
}
assert.equal((read('app.js').match(/<svg/g) || []).length, 0, 'app.js emits no SVG');
assert.ok((read('charts.js').match(/<svg/g) || []).length >= 2, 'charts.js owns the SVG');
assert.match(read('index.html'), /<script type="module" src="static\/app\.js">/, 'the app loads as a module');

// One axis and one scale per chart, however many series are compared.
const two = chart({label: 'test', series: [
  {name: 'a', pts: [[0, 1], [1, 3]]},
  {name: 'b', pts: [[0, 2], [1, 4]]},
]});
assert.equal((two.match(/data-x-axis/g) || []).length, 1, 'one x axis');
assert.equal((two.match(/data-y-axis/g) || []).length, 1, 'one y axis');
assert.equal((two.match(/data-axis="x"/g) || []).length, 2, 'x labels: floor and ceiling');
assert.equal((two.match(/data-axis="y"/g) || []).length, 2, 'y labels: floor and ceiling');

const one = chart({label: 'test', series: [{name: 'a', pts: [[0, 1], [1, 3]]}]});
assert.equal((one.match(/data-axis="y"/g) || []).length, 2, 'a second series adds no y axis');

// Same value, same pixel: both series share the one y scale.
const shared = chart({label: 'test', series: [
  {pts: [[0, 5]], dots: true}, {pts: [[0, 5]], dots: true},
]});
const cys = [...shared.matchAll(/cy="([\d.]+)"/g)].map(m => +m[1]);
assert.equal(cys.length, 2);
assert.equal(cys[0], cys[1], 'series share one scale');

// Higher value maps to a higher point (smaller pixel y): y is inverted exactly once.
const mono = chart({label: 'test', series: [{pts: [[0, 0], [0, 10]], dots: true}]});
const ys = [...mono.matchAll(/cy="([\d.]+)"/g)].map(m => +m[1]);
assert.ok(ys[0] > ys[1], 'y is inverted once');
const Y = linearScale(0, 10, 100, 0);
assert.ok(Y(0) > Y(5) && Y(5) > Y(10), 'linearScale is monotone');
assert.equal(Y(0), 100);
assert.equal(Y(10), 0);

// Every series colour comes from the palette, and the palette is a documented CB-safe set.
const colours = [...two.matchAll(/(?:stroke|fill)="(#[0-9a-fA-F]{6})"/g)].map(m => m[1].toUpperCase());
assert.ok(colours.length >= 2, 'series are coloured');
for (const c of colours) assert.ok(PALETTE.map(x => x.toUpperCase()).includes(c), `${c} is in the palette`);
assert.equal(palette(0), PALETTE[0]);
assert.equal(palette(PALETTE.length), PALETTE[0], 'palette wraps');

// Okabe-Ito (2008), the standard colour-blind-safe qualitative palette, plus a pairwise RGB
// distance floor so no two entries can be confused.
const OKABE_ITO = ['#0072B2', '#D55E00', '#009E73', '#CC79A7', '#56B4E9', '#E69F00', '#F0E442', '#000000'];
const rgb = h => [1, 3, 5].map(i => parseInt(h.slice(i, i + 2), 16));
for (const c of PALETTE) assert.ok(OKABE_ITO.includes(c.toUpperCase()), `${c} is Okabe-Ito`);
for (let i = 0; i < PALETTE.length; i++) {
  for (let j = i + 1; j < PALETTE.length; j++) {
    const a = rgb(PALETTE[i]), b = rgb(PALETTE[j]);
    const d = Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
    assert.ok(d >= 60, `${PALETTE[i]} and ${PALETTE[j]} are ${d.toFixed(0)} apart`);
  }
}

// Diagrams use the same frame, so the <svg> tag still lives in one place.
const f = frame({W: 100, H: 50, label: 'a graph', body: '<circle cx="1" cy="2" r="3"/>'});
assert.match(f, /^<svg viewBox="0 0 100 50" role="img" aria-label="a graph">/);
assert.match(f, /<circle cx="1" cy="2" r="3"\/><\/svg>$/);

console.log('charts ok: one component, one x/y scale, Okabe-Ito palette, no SVG in app.js');
