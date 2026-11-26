#!/usr/bin/env bash
# Studio accessibility gate: contrast, labels, focus, tab order and the keyboard path.
#
#   scripts/studio_a11y.sh [--check | --list]
#
#   --check   fail on any failure (the default, so CI can call it with no arguments)
#   --list    print every contrast pair and its ratio, then the checks
#
# Reads studio/static/style.css, index.html and app.js; STUDIO_CSS, STUDIO_HTML and STUDIO_JS
# override those paths, which is how the break test points it at a deliberately broken copy.
set -uo pipefail
cd "$(dirname "$0")/.."
mode=--check
while [ $# -gt 0 ]; do
    case "$1" in
    --check) mode=--check ;;
    --list) mode=--list ;;
    -h | --help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "studio_a11y: unknown argument: $1" >&2; exit 2 ;;
    esac
    shift
done
exec node scripts/studio_a11y.mjs "$mode"
