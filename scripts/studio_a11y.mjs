#!/usr/bin/env node
// Studio accessibility gate. Reads the real style.css, index.html and app.js and checks the four
// claims the UI makes: readable text, labelled fields, a visible focus ring, and a keyboard path
// to run and cancel. Run through scripts/studio_a11y.sh, or directly as `node scripts/studio_a11y.mjs`.
//
//   --check   exit 1 on any failure (default)
//   --list    print every contrast pair with its ratio
//
// Paths are resolved from this file's repository root and can be overridden with STUDIO_CSS,
// STUDIO_HTML and STUDIO_JS, which is how the deliberate-break test feeds in a broken copy.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const pick = (env, rel) => path.resolve(ROOT, process.env[env] || rel);
const CSS = pick("STUDIO_CSS", "studio/static/style.css");
const HTML = pick("STUDIO_HTML", "studio/static/index.html");
const JS = pick("STUDIO_JS", "studio/static/app.js");
const list = process.argv.includes("--list");

const fails = [];
const fail = (msg) => fails.push(msg);
const read = (p) => {
  try { return fs.readFileSync(p, "utf8"); }
  catch (e) { console.error(`studio_a11y: cannot read ${p}: ${e.message}`); process.exit(2); }
};
const lineAt = (text, i) => text.slice(0, i).split("\n").length;
const css = read(CSS), html = read(HTML), js = read(JS);

// ---- token blocks -------------------------------------------------------------------------
const inner = (text, re) => {
  const m = re.exec(text);
  if (!m) return null;
  const open = text.indexOf("{", m.index);
  let depth = 0;
  for (let i = open; i < text.length; i++) {
    if (text[i] === "{") depth++;
    else if (text[i] === "}" && --depth === 0) return { body: text.slice(open + 1, i), start: m.index };
  }
  return null;
};
const tokens = (body) => Object.fromEntries(
  [...body.matchAll(/--([\w-]+)\s*:\s*([^;]+);/g)].map((m) => [m[1], m[2].trim()]));

const lightBody = inner(css, /^:root\s*\{/m);
const mediaBody = inner(css, /@media\s*\(prefers-color-scheme:\s*dark\)/);
const mediaDark = mediaBody && inner(mediaBody.body, /:root:not\(\[data-theme=light\]\)/);
const attrBody = inner(css, /:root\[data-theme=dark\]/);
for (const [name, b] of [["light", lightBody], ["dark media", mediaDark], ["dark attribute", attrBody]]) {
  if (!b) fail(`token block: ${name} block not found in ${CSS}`);
}
if (fails.length) { report(); }

const light = tokens(lightBody.body);
const darkMediaTokens = { ...light, ...tokens(mediaDark.body) };
const darkAttrTokens = { ...light, ...tokens(attrBody.body) };
const themes = [["light", light], ["dark-media", darkMediaTokens], ["dark-attribute", darkAttrTokens]];

// ---- contrast -----------------------------------------------------------------------------
// A pair is (foreground token, background token, where it is used). The evidence regexes are
// matched against style.css so a pair cannot outlive the rule that makes it real text: delete or
// rename the rule and this gate stops, instead of silently checking an unused colour.
const PAIRS = [
  ["fg", "bg", "body text", [/body\s*\{[^}]*color:\s*var\(--fg\)/s, /body\s*\{[^}]*background:\s*var\(--bg\)/s]],
  ["fg", "card", "panel and card text", [/\.panel\s*\{[^}]*background:\s*var\(--card\)/s, /body\s*\{[^}]*color:\s*var\(--fg\)/s]],
  ["fg", "code", "code and log text", [/code\s*\{[^}]*background:\s*var\(--code\)/s, /\.log\s*\{[^}]*background:\s*var\(--code\)/s]],
  ["muted", "bg", "muted text on the page", [/\.muted\s*\{[^}]*color:\s*var\(--muted\)/s]],
  ["muted", "card", "table heads and card keys", [/th\s*\{[^}]*color:\s*var\(--muted\)/s, /\.card \.k\s*\{[^}]*color:\s*var\(--muted\)/s]],
  ["link", "bg", "links on the page", [/a\s*\{\s*color:\s*var\(--link\)/s]],
  ["link", "card", "links and quiet buttons on a panel", [/button\[type=button\]\s*\{[^}]*color:\s*var\(--link\)/s]],
  ["pos", "bg", "positive PnL on the page", [/\.pos\s*\{[^}]*color:\s*var\(--pos\)/s]],
  ["pos", "card", "positive PnL in a table", [/\.pos\s*\{[^}]*color:\s*var\(--pos\)/s]],
  ["neg", "bg", "negative PnL on the page", [/\.neg\s*\{[^}]*color:\s*var\(--neg\)/s]],
  ["neg", "card", "negative PnL in a table", [/\.neg\s*\{[^}]*color:\s*var\(--neg\)/s]],
  ["bid", "card", "bid prices in the ladder", [/\.lvl\.bid \.px\s*\{[^}]*color:\s*var\(--bid\)/s]],
  ["ask", "card", "ask prices in the ladder", [/\.lvl\.ask \.px\s*\{[^}]*color:\s*var\(--ask\)/s]],
  ["on-accent", "accent", "button and pill text", [/button\s*\{[^}]*background:\s*var\(--accent\)[^}]*color:\s*var\(--on-accent\)/s, /\.pill\s*\{[^}]*background:\s*var\(--accent\)[^}]*color:\s*var\(--on-accent\)/s]],
  ["on-neg", "neg-fill", "bad toast text", [/\.toast\.bad\s*\{[^}]*background:\s*var\(--neg-fill\)[^}]*color:\s*var\(--on-neg\)/s]],
  ["bg", "fg", "toast text", [/\.toast\s*\{[^}]*background:\s*var\(--fg\)[^}]*color:\s*var\(--bg\)/s]],
];

const rgb = (v) => {
  const m = /^#([0-9a-f]{3}|[0-9a-f]{6})$/i.exec(String(v).trim());
  if (!m) return null;
  const h = m[1].length === 3 ? m[1].replace(/./g, (c) => c + c) : m[1];
  return [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16));
};
const lum = ([r, g, b]) => {
  const f = (c) => { const s = c / 255; return s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4; };
  return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
};
const ratio = (a, b) => {
  const [hi, lo] = [lum(rgb(a)), lum(rgb(b))].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
};

let pairs = 0, min = Infinity, minWhere = "";
for (const [fgTok, bgTok, where, evidence] of PAIRS) {
  for (const re of evidence) {
    if (!re.test(css)) fail(`usage: ${fgTok}/${bgTok} (${where}) has no rule left in ${path.basename(CSS)} (${re})`);
  }
  for (const [theme, t] of themes) {
    const fg = t[fgTok], bg = t[bgTok];
    if (!fg || !bg) { fail(`token: ${theme} is missing --${fgTok} or --${bgTok} for ${where}`); continue; }
    const r = ratio(fg, bg);
    pairs++;
    if (list) console.log(`${theme.padEnd(15)} ${`${fgTok}/${bgTok}`.padEnd(18)} ${r.toFixed(2).padStart(6)}  ${fg} on ${bg}  ${where}`);
    if (r < min) { min = r; minWhere = `${theme} ${fgTok} on ${bgTok}`; }
    if (r < 4.5) fail(`contrast: ${theme} ${fgTok} (${fg}) on ${bgTok} (${bg}) is ${r.toFixed(2)}:1, under 4.5:1 (${where})`);
  }
}

// ---- labels in index.html and in generated markup -----------------------------------------
const labelSpans = [...html.matchAll(/<label\b[^>]*>[\s\S]*?<\/label>/g)]
  .map((m) => ({ start: m.index, end: m.index + m[0].length }));
let htmlControls = 0;
for (const m of html.matchAll(/<(input|select|textarea)\b([^>]*)>/g)) {
  const attrs = m[2];
  if (/\btype\s*=\s*["']?hidden/i.test(attrs)) continue;
  htmlControls++;
  const named = /\baria-label(ledby)?\s*=/i.test(attrs);
  const wrapped = labelSpans.some((s) => s.start < m.index && m.index < s.end);
  if (!named && !wrapped) fail(`label: ${m[1]} at index.html:${lineAt(html, m.index)} has no <label> wrapper or aria-label`);
}
for (const m of html.matchAll(/<label\b[^>]*>/g)) {
  const close = html.indexOf("</label>", m.index);
  if (close < 0) fail(`label: unclosed <label> at index.html:${lineAt(html, m.index)}`);
}

// Every control in a template literal: either wrapped by a label, or explicitly named.
let jsControls = 0;
for (const m of js.matchAll(/<input\b[^>]*>/g)) {
  jsControls++;
  const named = /\baria-label(ledby)?\s*=/i.test(m[0]);
  const before = js.slice(0, m.index);
  const wrapped = before.lastIndexOf("<label") > before.lastIndexOf("</label>");
  if (!named && !wrapped) fail(`label: generated input at app.js:${lineAt(js, m.index)} has no <label> wrapper or aria-label`);
}
if (!/paramInputs[\s\S]{0,160}<label>/.test(js)) fail("label: paramInputs no longer wraps its generated inputs in a <label>");
if (htmlControls === 0) fail("label: no controls found in index.html");

// ---- visible focus ------------------------------------------------------------------------
const REQUIRED_FOCUS = ["button", "input", "select", "textarea", "a", "summary"];
const focusSelectors = [];
for (const m of css.matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
  if (!m[1].includes(":focus-visible")) continue;
  for (const s of m[1].split(",")) focusSelectors.push(s.trim().replace(/\s+/g, " "));
  if (!/outline\s*:\s*(?!none)[^;]+|box-shadow\s*:/i.test(m[2])) fail("focus: a :focus-visible rule declares no outline or box-shadow");
}
for (const el of REQUIRED_FOCUS) {
  if (!focusSelectors.includes(`${el}:focus-visible`)) fail(`focus: ${el}:focus-visible is missing from the visible-focus selector`);
}

// ---- tab order ----------------------------------------------------------------------------
let tabindex = 0;
for (const text of [html, js]) {
  for (const m of text.matchAll(/tabindex\s*=\s*["']?(-?\d+)/gi)) {
    tabindex++;
    if (Number(m[1]) > 0) fail(`tabindex: value ${m[1]} at ${text === html ? "index.html" : "app.js"}:${lineAt(text, m.index)} is greater than 0`);
  }
}

// ---- keyboard path ------------------------------------------------------------------------
// A form submits on Enter with a native submit button. A form without one is allowed only when
// app.js owns it (the models redraw on input) and cancels the implicit submission.
const modelGuard = /Object\.entries\(MODELS\)/.test(js) && /f\.onsubmit\s*=\s*e\s*=>\s*e\.preventDefault\(\)/.test(js);
let forms = 0, submitForms = 0, guardedForms = 0;
for (const m of html.matchAll(/<form\b([^>]*)>([\s\S]*?)<\/form>/g)) {
  forms++;
  const attrs = m[1], body = m[2];
  const id = (/\bid\s*=\s*"([^"]+)"/.exec(attrs) || [])[1];
  const cls = (/\bclass\s*=\s*"([^"]+)"/.exec(attrs) || [])[1] || "";
  const submit = [...body.matchAll(/<button\b([^>]*)>/g)]
    .some((b) => !/\btype\s*=\s*["']?(button|reset)/i.test(b[1]));
  const where = id ? `#${id}` : `form.${cls}`;
  if (submit) {
    submitForms++;
    if (!id) { fail(`keyboard: submit form at index.html:${lineAt(html, m.index)} has no id, so its handler cannot be found`); continue; }
    const at = js.indexOf(`$('#${id}').onsubmit`);
    if (at < 0) fail(`keyboard: ${where} has a submit button but app.js binds no onsubmit handler`);
    else if (!/preventDefault\(\)/.test(js.slice(at, at + 600))) fail(`keyboard: ${where} onsubmit does not call preventDefault, so Enter reloads the page`);
  } else if (/\bmodel\b/.test(cls) && modelGuard) {
    guardedForms++;
  } else {
    fail(`keyboard: ${where} at index.html:${lineAt(html, m.index)} has no native submit button`);
  }
}
if (forms === 0) fail("keyboard: no forms found in index.html");
for (const action of ["cancel", "kill"]) {
  if (!new RegExp(`<button[^>]*data-${action}=`).test(js)) fail(`keyboard: no native <button data-${action}=...> in app.js, so the ${action} path may not be reachable from the keyboard`);
  if (new RegExp(`<(a|div|span)[^>]*data-${action}=`).test(js)) fail(`keyboard: data-${action} is attached to a non-button element in app.js`);
}
if (!/<button[^>]*type="submit"|requestSubmit\(\)/.test(html + js)) {
  // Enter on a form with a submit button is native; requestSubmit on the replay shortcut is not required.
}

// ---- result -------------------------------------------------------------------------------
function report() {
  if (!fails.length) return;
  console.error("studio_a11y: FAIL");
  for (const f of fails) console.error("  " + f);
  console.error(`studio_a11y: ${fails.length} failure(s)`);
  process.exit(1);
}
report();
console.log(`studio_a11y: OK  contrast pairs ${pairs} (${themes.length} themes, min ${min.toFixed(2)}:1 at ${minWhere}, floor 4.5)`);
console.log(`studio_a11y: OK  controls ${htmlControls + jsControls} (html ${htmlControls}, generated ${jsControls}); focus ${REQUIRED_FOCUS.length}/${REQUIRED_FOCUS.length}; forms ${forms} (${submitForms} submit, ${guardedForms} Enter-guarded); tabindex ${tabindex}`);
