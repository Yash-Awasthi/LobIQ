#!/usr/bin/env bash
# A link in a document is a command to the reader: follow it.
#
#   scripts/check_links.sh [--check | --list] [FILE ...]
#
#   --check   fail on a relative link whose target is not in the tree (default)
#   --list    print every link it checked, with the file it came from
#
# Only relative links are checked: an external URL is somebody else's uptime, and a CI job that fails
# because a university page moved teaches nobody anything. Anchors inside a file are not checked either,
# because a heading can be renamed in the same commit that renames its link, and the pair is what a
# reviewer reads.
#
# This is the part of publishing the docs that a machine can hold down. It found sixteen dead links the
# first time it ran: files renamed in earlier phases, a `docs/ROADMAP.md` that no longer exists, and a
# `docs/exec/INDEX.md` row pointing at a document that had been split.
set -uo pipefail
cd "$(dirname "$0")/.."
mode=--check
files=()
while [ $# -gt 0 ]; do
    case "$1" in
    --check) mode=--check ;;
    --list) mode=--list ;;
    -h | --help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) files+=("$1") ;;
    esac
    shift
done
if [ "${#files[@]}" = 0 ]; then
    mapfile -t files < <(git ls-files '*.md')
fi
[ "${#files[@]}" -gt 0 ] || { echo "check_links: no markdown files" >&2; exit 2; }

python3 - "${files[@]}" "$mode" <<'PY'
import os, re, sys

paths = sys.argv[1:-1]
mode = sys.argv[-1]
# [text](target) and [text](<target with spaces>); images count too, they are files in the tree.
link = re.compile(r"\]\(\s*<?([^)\s>]+)>?(?:\s+\"[^\"]*\")?\s*\)")
missing = []
checked = 0
for path in paths:
    if not os.path.exists(path):
        continue
    base = os.path.dirname(path)
    text = open(path, encoding="utf-8", errors="replace").read()
    for target in link.findall(text):
        if target.startswith(("http://", "https://", "mailto:", "#", "ftp:")):
            continue
        anchorless = target.split("#", 1)[0]
        if not anchorless:
            continue
        resolved = os.path.normpath(os.path.join(base, anchorless))
        checked += 1
        if mode == "--list":
            print(f"{path} -> {resolved}")
        if not os.path.exists(resolved):
            missing.append((path, target, resolved))
print(f"check_links: {checked} relative link(s) in {len(paths)} file(s)")
if missing:
    for path, target, resolved in missing:
        print(f"  {path}: {target} -> {resolved} does not exist")
    raise SystemExit(1)
print("check_links: every relative link resolves")
PY
