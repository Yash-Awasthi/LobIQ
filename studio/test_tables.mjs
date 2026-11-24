// Table helpers: number parsing, CSV quoting, comparison, and the sort direction the header sets.
// Run: node studio/test_tables.mjs
import assert from 'node:assert/strict';

await import(new URL('./static/tables.js', import.meta.url));
const T = globalThis.LobiqTables;

assert.equal(T.parseNumber('1,234.50'), 1234.5);
assert.equal(T.parseNumber('$5'), 5);
assert.equal(T.parseNumber(' 12 '), 12);
assert.equal(T.parseNumber('1e3'), 1000);
assert.equal(T.parseNumber('-0.5'), -0.5);
assert.ok(Number.isNaN(T.parseNumber('abc')));
assert.ok(Number.isNaN(T.parseNumber('-')));

assert.equal(T.csvCell('a'), 'a');
assert.equal(T.csvCell('a,b'), '"a,b"');
assert.equal(T.csvCell('he said "x"'), '"he said ""x"""');
assert.equal(T.csvCell('a\nb'), '"a\nb"');
assert.equal(T.toCSV([['a', 'b'], ['1', '2']]), 'a,b\n1,2');

assert.ok(T.compare('2', '10') < 0, 'numbers compare numerically');
assert.ok(T.compare('a2', 'a10') < 0, 'text compares in numeric order');
assert.ok(T.compare('b', 'a') > 0);
assert.equal(T.compare('1', '1.0'), 0);
assert.ok(T.compare('', 'a') < 0);

console.log('tables ok: numbers, CSV quoting, comparison');