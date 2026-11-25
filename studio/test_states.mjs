// Loading, empty, running and error markup, and the tail a failed job keeps. Run: node studio/test_states.mjs
import assert from 'node:assert/strict';

await import(new URL('./static/ui.js', import.meta.url));
const U = globalThis.LobiqUI;

const lines = n => Array.from({length: n}, (_, i) => `line ${i + 1}`).join('\n');
assert.equal(U.lastLines(lines(60)).length, 50);
assert.equal(U.lastLines(lines(60))[0], 'line 11');
assert.deepEqual(U.lastLines('a\nb\n'), ['a', 'b']);
assert.deepEqual(U.lastLines(''), []);
assert.deepEqual(U.lastLines(null), []);

for (const kind of U.KINDS) {
  const html = U.stateHtml(kind, 'message');
  assert.ok(html.includes(`data-state="${kind}"`), kind + ': data-state');
  assert.ok(html.includes(`state-${kind}`), kind + ': class');
}
assert.ok(U.stateHtml('error', 'boom').includes('role="alert"'));
assert.ok(!U.stateHtml('loading', 'x').includes('<pre'), 'non-error keeps no log');

const tail = U.stateHtml('error', 'boom', lines(60));
assert.equal((tail.match(/line \d+/g) || []).length, 50, 'exactly 50 lines in the tail');
assert.ok(tail.includes('Copy last 50 lines'), 'copy control names the count');
assert.ok(!tail.includes('line 1\n'), 'line 1 dropped');

const escaped = U.stateHtml('error', '<x>', '<script>\nsecond');
assert.ok(escaped.includes('&lt;x&gt;') && escaped.includes('&lt;script&gt;'));
assert.ok(!escaped.includes('<script>'));

assert.throws(() => U.stateHtml('nope', 'x'), /unknown state/);
console.log('states ok: 5 kinds, 50-line tail, copy control, escaped');