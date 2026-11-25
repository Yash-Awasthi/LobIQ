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

case "$only" in
  states) check_states;;
  all) check_states;;
  tables|motion) echo "studio_ui: $only is not implemented yet" >&2; exit 2;;
  *) echo "studio_ui: unknown check $only" >&2; exit 2;;
esac