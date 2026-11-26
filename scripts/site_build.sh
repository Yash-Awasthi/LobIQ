#!/usr/bin/env bash
# The docs site, built the way the Pages job builds it: every docs/**/*.md rendered to HTML with the
# studio renderer, a .md link rewritten to the page it points at, and every non-markdown file that a
# document links to copied in, so the site is self-contained and a dead link is a real dead link.
#
#   scripts/site_build.sh [--out DIR]
#
# Default output is site/ (gitignored). Exit 0 prints the page count and the output directory; a link
# to a file that does not exist is left in place for scripts/check_site_links.sh to name, so the build
# never hides a broken link behind a rewrite.
set -uo pipefail
cd "$(dirname "$0")/.."
out=site
while [ $# -gt 0 ]; do
    case "$1" in
    --out) out=${2:?--out needs a directory}; shift ;;
    -h | --help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "site_build: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
[ -d docs ] || { echo "site_build: no docs directory (run from the repository root)" >&2; exit 2; }
rm -rf "$out"
mkdir -p "$out"
python3 - "$out" <<'PY'
import os, re, shutil, sys

out = os.path.abspath(sys.argv[1])
root = os.getcwd()
sys.path.insert(0, os.path.join(root, "studio"))
import render

LINK = re.compile(r'(?P<attr>href|src)="(?P<url>[^"]*)"')
SKIP = ("http://", "https://", "mailto:", "ftp:", "data:", "#")

def pages():
    found = []
    for dirpath, _, files in os.walk("docs"):
        for name in sorted(files):
            if name.endswith(".md"):
                found.append(os.path.join(dirpath, name).replace("\\", "/"))
    return sorted(found)

def rewrite(html, doc, copied):
    def one(m):
        url = m.group("url")
        if not url or url.startswith(SKIP):
            return m.group(0)
        target, anchor = (url.split("#", 1) + [""])[:2]
        anchor = ("#" + anchor) if anchor else ""
        here = os.path.dirname(doc)
        resolved = os.path.normpath(os.path.join(here, target or ".")).replace("\\", "/")
        if target.endswith(".md"):
            new = resolved[:-3] + ".html"
        elif target and os.path.exists(resolved):
            dest = os.path.join(out, resolved)
            if resolved not in copied:
                os.makedirs(os.path.dirname(dest) or out, exist_ok=True)
                if os.path.isdir(resolved):
                    shutil.copytree(resolved, dest, dirs_exist_ok=True)
                else:
                    shutil.copyfile(resolved, dest)
                copied.add(resolved)
            new = resolved
        else:
            new = resolved  # left in place on purpose: check_site_links names it
        rel = os.path.relpath(new, here).replace("\\", "/")
        return '%s="%s%s"' % (m.group("attr"), rel, anchor)
    return LINK.sub(one, html)

def wrap(title, body, here):
    base = here or "."
    home = os.path.relpath("index.html", base).replace("\\", "/")
    results = os.path.relpath("docs/results/README.html", base).replace("\\", "/")
    return (
        "<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n"
        "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
        "<title>%s</title>\n<style>\n"
        "body{font:16px/1.55 system-ui,sans-serif;margin:0 auto;max-width:60rem;padding:1.5rem;color:#1d1d1f}\n"
        "nav{border-bottom:1px solid #ddd;padding-bottom:.6rem;margin-bottom:1.4rem}\n"
        "nav a{color:#0550ae;text-decoration:none;margin-right:1rem}\n"
        "table{border-collapse:collapse}th,td{border:1px solid #ddd;padding:.3rem .55rem;text-align:left}\n"
        "code{background:#f5f5f7;padding:.1rem .25rem;border-radius:3px}\n"
        "pre{background:#f5f5f7;padding:.9rem;overflow:auto}blockquote{border-left:3px solid #ddd;margin:0;padding-left:1rem;color:#555}\n"
        "</style>\n</head>\n<body>\n<nav><a href=\"%s\">LobIQ docs</a><a href=\"%s\">Results</a></nav>\n"
        "<main>\n%s\n</main>\n</body>\n</html>\n"
    ) % (title, home, results, body)

files = pages()
if not files:
    sys.exit("site_build: no markdown under docs/")
copied = set()
index_rows = []
for doc in files:
    src = open(doc, encoding="utf-8").read()
    body = rewrite(render.document(src), doc, copied)
    page = doc[:-3] + ".html"
    dest = os.path.join(out, page)
    os.makedirs(os.path.dirname(dest) or out, exist_ok=True)
    title = render.title(src) or doc
    open(dest, "w", encoding="utf-8", newline="\n").write(wrap(title, body, os.path.dirname(page)))
    index_rows.append((page, title, render.summary(src).replace("|", "\\|")))

rows = "\n".join(
    '<tr><td><a href="%s">%s</a></td><td>%s</td></tr>' % (p, t, s) for p, t, s in index_rows
)
body = (
    "<h1>LobIQ documentation</h1>\n<p>%d pages, rendered from <code>docs/</code> by "
    "<code>scripts/site_build.sh</code>.</p>\n<table>\n<tr><th>page</th><th>first paragraph</th></tr>\n%s\n</table>"
    % (len(index_rows), rows)
)
open(os.path.join(out, "index.html"), "w", encoding="utf-8", newline="\n").write(wrap("LobIQ documentation", body, ""))
print("site_build: %d page(s) in %s" % (len(index_rows) + 1, out))
PY