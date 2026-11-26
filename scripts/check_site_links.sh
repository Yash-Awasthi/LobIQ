#!/usr/bin/env bash
# Every relative link in a built site resolves.
#
#   scripts/check_site_links.sh [DIR] [--list]
#
# DIR defaults to site/. Only href and src attributes are read, only relative targets are checked:
# http(s), mailto, data and fragments are somebody else's uptime or the same page. A missing target is
# printed with the page that links it, and the exit code is 1.
set -uo pipefail
dir=site
mode=--check
while [ $# -gt 0 ]; do
    case "$1" in
    --list) mode=--list ;;
    -h | --help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "check_site_links: unknown argument $1" >&2; exit 2 ;;
    *) dir=$1 ;;
    esac
    shift
done
[ -d "$dir" ] || { echo "check_site_links: no directory $dir (build it with scripts/site_build.sh)" >&2; exit 2; }
python3 - "$dir" "$mode" <<'PY'
import os, re, sys

site, mode = sys.argv[1], sys.argv[2]
attr = re.compile(r'(?:href|src)="([^"]*)"')
skip = ("http://", "https://", "mailto:", "ftp:", "data:", "//", "#")
missing, checked, pages = [], 0, 0
for dirpath, _, files in os.walk(site):
    for name in sorted(files):
        if not name.endswith(".html"):
            continue
        path = os.path.join(dirpath, name)
        pages += 1
        text = open(path, encoding="utf-8", errors="replace").read()
        for url in attr.findall(text):
            if not url or url.startswith(skip):
                continue
            target = url.split("#", 1)[0]
            if not target:
                continue
            resolved = os.path.normpath(os.path.join(os.path.dirname(path), target))
            checked += 1
            if mode == "--list":
                print("%s -> %s" % (os.path.relpath(path, site), os.path.relpath(resolved, site)))
            if not os.path.exists(resolved):
                missing.append((os.path.relpath(path, site), url, os.path.relpath(resolved, site)))
print("check_site_links: %d link(s) in %d page(s)" % (checked, pages))
if missing:
    for page, url, resolved in missing:
        print("  %s: %s -> %s does not exist" % (page, url, resolved))
    raise SystemExit(1)
print("check_site_links: every relative link resolves")
PY