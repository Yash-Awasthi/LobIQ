// Shared UI atoms for the studio: one status block for loading, empty, running and error, the tail
// of a failed job, and a scroll that respects a reduced-motion request. Loaded before app.js.
(() => {
  const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c]));
  const KINDS = ['loading', 'empty', 'running', 'error', 'ok'];

  // The last n lines of a log; a trailing newline does not count as a line.
  function lastLines(text, n = 50) {
    const lines = String(text ?? '').replace(/\r\n/g, '\n').split('\n');
    if (lines.length && lines[lines.length - 1] === '') lines.pop();
    return lines.slice(-n);
  }

  // One status region per answer. Error keeps the tool's last 50 lines and a copy control;
  // every kind carries data-state so a test or a screenshot can name it.
  function stateHtml(kind, message, lines) {
    if (!KINDS.includes(kind)) throw new Error('unknown state: ' + kind);
    const body = esc(message ?? '');
    if (kind !== 'error') {
      return `<div class="state state-${kind}" data-state="${kind}" role="status">${body}</div>`;
    }
    const text = Array.isArray(lines) ? lines.join('\n') : (lines ?? '');
    const tail = lastLines(text, 50);
    const pre = tail.length ? `<pre class="log" data-tail>${esc(tail.join('\n'))}</pre>` : '';
    const copy = tail.length
      ? `<button type="button" class="link" data-copy="tail">Copy last ${tail.length} line${tail.length === 1 ? '' : 's'}</button>`
      : '';
    return `<div class="state state-error banner" data-state="error" role="alert">${body}${pre}${copy}</div>`;
  }

  // Clipboard with a selection fallback for non-secure contexts (the studio is plain http on loopback).
  async function copyText(text) {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {
      const ta = document.createElement('textarea');
      ta.value = text;
      ta.setAttribute('readonly', '');
      ta.style.position = 'fixed';
      ta.style.opacity = '0';
      document.body.append(ta);
      ta.select();
      let ok = false;
      try { ok = document.execCommand('copy'); } catch {}
      ta.remove();
      return ok;
    }
  }

  // Reduced motion: a reader who asked for it gets an instant jump, everyone else a smooth scroll.
  // The media query is the only signal the platform gives, and it can change while the page is open.
  function reveal(el) {
    if (!el || !el.scrollIntoView) return;
    const reduce = typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches;
    el.scrollIntoView({behavior: reduce ? 'auto' : 'smooth'});
  }

  globalThis.LobiqUI = {lastLines, stateHtml, copyText, reveal, KINDS};
})();