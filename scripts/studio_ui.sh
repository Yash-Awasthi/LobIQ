#!/usr/bin/env bash
# Studio interface gates: one --check per M5.4 row, each runnable in CI.
#   scripts/studio_ui.sh --check [--only states|tables|motion|all]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
only=all
mode=
while [ $# -gt 0 ]; do
  case "$1" in
    --check) mode=check; shift;;
    --only) only=${2:-}; shift 2;;
    *) echo "usage: scripts/studio_ui.sh --check [--only states|tables|motion|all]" >&2; exit 2;;
  esac
done
[ "$mode" = check ] || { echo "usage: scripts/studio_ui.sh --check [--only states|tables|motion|all]" >&2; exit 2; }

fail() { echo "studio_ui: $*" >&2; exit 1; }
APP="$ROOT/studio/static/app.js"
HTML="$ROOT/studio/static/index.html"
CSS="$ROOT/studio/static/style.css"

check_states() {
  node "$ROOT/studio/test_states.mjs" || fail "state markup test failed"
  grep -q "setState(statusEl, 'loading'" "$APP" || fail "no loading state on a job"
  grep -q "setState(statusEl, 'running'" "$APP" || fail "no running state on a job"
  grep -q "setState(statusEl, 'ok'" "$APP" || fail "no success state on a job"
  grep -q "setState(statusEl, 'error'" "$APP" || fail "no error state on a job"
  n=$(grep -c "LobiqUI.stateHtml('empty'" "$APP")
  [ "$n" -ge 6 ] || fail "only $n empty states; every listing page needs one"
  if grep -q 'statusEl.textContent =' "$APP"; then fail "a status is still plain text, not a state block"; fi
  grep -q '\[data-copy\]' "$APP" || fail "no copy control for a failed tool"
  for id in bt-status paper-status an-status book-header mk-cards recent jobtable paper-list lb-wrap days; do
    grep -q "id=\"$id\"" "$HTML" || fail "page anchor #$id is missing"
  done
  u=$(grep -n 'static/ui.js' "$HTML" | cut -d: -f1)
  a=$(grep -n 'static/app.js' "$HTML" | cut -d: -f1)
  [ -n "$u" ] && [ -n "$a" ] && [ "$u" -lt "$a" ] || fail "ui.js must load before app.js"
  echo "states ok: loading, running, ok and error wired; $n empty states; failed tools keep 50 lines and a copy control"
}

check_tables() {
  node "$ROOT/studio/test_tables.mjs" || fail "table helper test failed"
  grep -q 'position: sticky' "$ROOT/studio/static/tables.css" || fail "no sticky table header"
  grep -q 'max-height: 70vh' "$ROOT/studio/static/tables.css" || fail "no bounded table scroll box"
  grep -q 'LobiqTables.enhanceAll()' "$APP" || fail "tables are not enhanced after a refresh"
  grep -q "LobiqTables.enhance(wrap.querySelector('table'))" "$APP" || fail "leaderboard table is not enhanced"
  grep -q 'aria-sort' "$ROOT/studio/static/tables.js" || fail "sortable headers do not report direction"
  grep -q 'data-csv' "$ROOT/studio/static/tables.js" || fail "no copy-as-CSV control"
  grep -q "LobiqUI.copyText(csvOf(table))" "$ROOT/studio/static/tables.js" || fail "CSV is not copied through the shared clipboard"
  n=$(grep -o '<th class="n"' "$HTML" | wc -l | tr -d ' ')
  [ "$n" -ge 5 ] || fail "only $n numeric header cells are marked"
  grep -q "k === 'kill' ? '' : 'n'" "$APP" || fail "paper replay columns are not numeric"
  css=$(grep -n 'static/tables.css' "$HTML" | cut -d: -f1)
  a=$(grep -n 'static/app.js' "$HTML" | cut -d: -f1)
  [ -n "$css" ] && [ -n "$a" ] && [ "$css" -lt "$a" ] || fail "tables.css must load before app.js"
  echo "tables ok: sticky header, $n numeric headers, sortable with aria-sort, copy-as-CSV"
}
check_motion() {
  py -3 "$ROOT/studio/test_noscript.py" >/dev/null 2>&1 || fail "no-JavaScript report list test failed"
  grep -q 'prefers-reduced-motion: reduce' "$CSS" || fail "no reduced-motion media query"
  grep -q 'scroll-behavior: auto' "$CSS" || fail "reduced motion does not reset scroll behaviour"
  n=$(grep -c 'reveal(el)' "$APP")
  [ "$n" -ge 3 ] || fail "only $n scrolls go through reveal()"
  grep -q "prefers-reduced-motion: reduce" "$ROOT/studio/static/ui.js" || fail "the scroll decision does not read the media query"
  grep -q 'def noscript_html' "$ROOT/studio/server.py" || fail "no no-JavaScript report list"
  n=$(grep -c 'noscript_html(' "$ROOT/studio/server.py")
  [ "$n" -ge 3 ] || fail "noscript_html is defined but not injected into both pages"
  echo "motion ok: reduced-motion media query and scroll decision in ui.js, $n reveal calls, no-JS report list injected into the served and snapshot pages"
}
case "$only" in
  states) check_states;;
  all) check_states; check_tables; check_motion;;
  tables) check_tables;;
  motion) check_motion;;
  *) echo "studio_ui: unknown check $only" >&2; exit 2;;
esac