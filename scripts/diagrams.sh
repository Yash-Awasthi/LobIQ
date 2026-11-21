#!/usr/bin/env bash
# One generated diagram per subsystem, read from the source rather than drawn by hand.
#
#   scripts/diagrams.sh --write     regenerate every file in docs/diagrams
#   scripts/diagrams.sh --check     fail on a stale or missing diagram, or one the page does not show
#
# Why: a hand-drawn box diagram is a picture of what someone remembered. These are read from the
# headers and the studio sources, so a new declaration or a moved include changes the picture, and a
# stale one fails the gate. The page that shows them is checked too, so a diagram cannot be generated
# and then forgotten.
#
# What is not generated: the prose around the pictures, and the choice of subsystem. Which files make
# up a subsystem is a decision; what those files declare and include is a fact.
set -uo pipefail
cd "$(dirname "$0")/.."
mode=${1:---check}
case "$mode" in
    --write | --check) ;;
    -h | --help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "diagrams: unknown argument $mode (try --write or --check)" >&2; exit 2 ;;
esac
python3 - "$mode" <<'PY'
import json
import os
import re
import subprocess
import sys

MODE = sys.argv[1]
OUT = "docs/diagrams"
PAGE = "docs/exec/DIAGRAMS.md"
MAX_CHIPS = 6
COLS = 4
BOX_W, GAP_X, GAP_Y = 240, 30, 74
PAD, HEADER, ROW, FOOT = 12, 22, 16, 8
MARGIN = 34

STYLE = """<style>
.title{font:600 17px system-ui,-apple-system,'Segoe UI',sans-serif;fill:#111827}
.sub{font:12px system-ui,-apple-system,'Segoe UI',sans-serif;fill:#5b6472}
.fname{font:600 12px ui-monospace,SFMono-Regular,Consolas,monospace;fill:#111827}
.chip{font:11px ui-monospace,SFMono-Regular,Consolas,monospace;fill:#4b5563}
.foot{font:11px system-ui,-apple-system,'Segoe UI',sans-serif;fill:#7a828e}
.own{fill:#f7f9ff;stroke:#3b5bdb;stroke-width:1.2}
.ext{fill:#fbfbfc;stroke:#c7cbd6;stroke-width:1.2;stroke-dasharray:4 3}
.edge{fill:none;stroke:#9aa3b2;stroke-width:1.1}
</style>"""

DECL = re.compile(r"^(?:template\s*<[^>]*>\s*)?(class|struct|enum\s+class|union)\s+([A-Za-z_]\w*)")
USING = re.compile(r"^using\s+([A-Za-z_]\w*)\s*=")
INCLUDE = re.compile(r'^#include\s+"([^"]+)"')

# The studio's runtime files. Tests (test_*) are deliberately not drawn: they exercise the system,
# they are not part of it. A rename here fails the check rather than silently shrinking the picture.
STUDIO = (
    "studio/catalog.json",
    "studio/metrics.py",
    "studio/server.py",
    "studio/static/app.js",
    "studio/static/index.html",
    "studio/static/models.js",
    "studio/static/style.css",
    "studio/static/viz.js",
)


def path_of(name):
    # Forward slashes on every platform: the message is read by a person, and a check that prints a
    # different path on Windows than on CI is a check whose output nobody can paste into an issue.
    return OUT + "/" + name + ".svg"


def read(path):
    with open(path, encoding="utf-8", newline="") as fh:
        return fh.read()


def ls_files(pattern):
    res = subprocess.run(["git", "ls-files", "-z", "--", pattern],
                         capture_output=True, check=True)
    return [p for p in res.stdout.decode("utf-8").split("\0") if p]


def esc(text):
    return (text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
            .replace('"', "&quot;"))


def capped(chips):
    if len(chips) <= MAX_CHIPS:
        return list(chips)
    return list(chips[:MAX_CHIPS]) + ["+%d more" % (len(chips) - MAX_CHIPS)]


def cpp_chips(path):
    chips = []
    for line in read(path).splitlines():
        m = DECL.match(line)
        if m:
            chips.append("%s %s" % (" ".join(m.group(1).split()), m.group(2)))
            continue
        m = USING.match(line)
        if m:
            chips.append("using " + m.group(1))
    return chips


def cpp_includes(path):
    found = []
    for line in read(path).splitlines():
        m = INCLUDE.match(line)
        if m:
            found.append(m.group(1))
    return found


def cpp_graph(roots, known):
    nodes = set(roots)
    for p in roots:
        for inc in cpp_includes(p):
            q = "src/" + inc
            if q in known:
                nodes.add(q)
    edges = set()
    for p in nodes:
        for inc in cpp_includes(p):
            q = "src/" + inc
            if q in nodes and q != p:
                edges.add((p, q))
    return sorted(nodes), sorted(edges)


def studio_chips(path):
    text = read(path)
    items = []
    if path.endswith(".py"):
        # Classes first: the shape of a module is what it defines, not the first helpers it happens
        # to declare.
        items = ["%s %s" % (m.group(1), m.group(2))
                 for m in re.finditer(r"^(class|def)\s+([A-Za-z_]\w*)", text, re.M)]
        items.sort(key=lambda s: 0 if s.startswith("class ") else 1)
    elif path.endswith(".js"):
        items = ["globalThis." + m.group(1)
                 for m in re.finditer(r"(?:globalThis|window)\.(\w+)\s*=", text)]
        items += ["%s %s" % (m.group(1), m.group(2))
                  for m in re.finditer(r"^(function|class|const|let)\s+([A-Za-z_]\w*)", text, re.M)]
    elif path.endswith(".html"):
        items = []
        for m in re.finditer(r'(?:src|href)="([^"]+)"', text):
            ref = m.group(1)
            if "://" in ref or ref.startswith("about:"):
                continue
            items.append("loads " + ref)
    elif path.endswith(".json"):
        doc = json.loads(text)
        for key, val in doc.items():
            if key.startswith("_"):
                continue
            if isinstance(val, (list, dict)):
                items.append("%s (%d)" % (key, len(val)))
            else:
                items.append("%s = %s" % (key, val))
    elif path.endswith(".css"):
        items = [m.group(1) for m in re.finditer(r"^([.#][A-Za-z][\w-]*)", text, re.M)]
    seen, uniq = set(), []
    for item in items:
        if item not in seen:
            seen.add(item)
            uniq.append(item)
    return uniq


def studio_edges():
    have = set(STUDIO)
    base = {os.path.basename(p): p for p in STUDIO}
    edges = set()
    for p in STUDIO:
        text = read(p)
        if p.endswith(".py"):
            for m in re.finditer(r"^(?:from\s+([A-Za-z_]\w*)\s+import|import\s+([A-Za-z_]\w*))",
                                 text, re.M):
                q = "studio/%s.py" % (m.group(1) or m.group(2))
                if q in have and q != p:
                    edges.add((p, q))
        if p.endswith(".html"):
            # The page is served from studio/, so its asset URLs resolve against that root, not
            # against the folder the file happens to sit in.
            for m in re.finditer(r'(?:src|href)="([^"]+)"', text):
                ref = m.group(1)
                if "://" in ref or ref.startswith("about:"):
                    continue
                for root in (os.path.dirname(p), "studio"):
                    q = os.path.normpath(os.path.join(root, ref)).replace(os.sep, "/")
                    if q in have and q != p:
                        edges.add((p, q))
                        break
        for m in re.finditer(r"""["']([A-Za-z0-9_.-]+)["']""", text):
            q = base.get(m.group(1))
            if q and q != p:
                edges.add((p, q))
    exports = {}
    for p in STUDIO:
        if p.endswith(".js"):
            for m in re.finditer(r"(?:globalThis|window)\.(\w+)\s*=", read(p)):
                exports[m.group(1)] = p
    for p in STUDIO:
        if p.endswith(".js"):
            text = read(p)
            for name in sorted(exports):
                if exports[name] != p and re.search(r"\b%s\b" % re.escape(name), text):
                    edges.add((p, exports[name]))
    return sorted(edges)


def layers(nodes, edges):
    rank = dict.fromkeys(nodes, 0)
    for _ in range(len(nodes) + 1):
        moved = False
        for a, b in edges:
            if rank[b] < rank[a] + 1:
                rank[b] = rank[a] + 1
                moved = True
        if not moved:
            break
    groups = {}
    for n in nodes:
        groups.setdefault(rank[n], []).append(n)
    return [sorted(groups[r]) for r in sorted(groups)]


def box_height(chips):
    return HEADER + ROW * len(chips) + FOOT


def render(title, sub_lines, nodes, edges, chips, own, footer):
    rows = []
    y = 56 + 17 * len(sub_lines) + 16
    for group in layers(nodes, edges):
        for i in range(0, len(group), COLS):
            row = group[i:i + COLS]
            rows.append((row, y))
            y += max(box_height(chips[n]) for n in row) + GAP_Y
    height = y - GAP_Y + 40
    cols = max(len(row) for row, _ in rows)
    width = MARGIN * 2 + cols * BOX_W + (cols - 1) * GAP_X
    pos = {}
    for row, top in rows:
        for i, n in enumerate(row):
            pos[n] = (MARGIN + i * (BOX_W + GAP_X), top)

    out = []
    add = out.append
    add('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d" '
        'role="img" aria-label="%s">' % (width, height, width, height, esc(title)))
    add("<title>%s</title>" % esc(title))
    add(STYLE)
    add('<defs><marker id="arrow" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" '
        'markerHeight="7" orient="auto"><path d="M0 0 L8 4 L0 8 Z" fill="#9aa3b2"/></marker></defs>')
    add('<rect width="%d" height="%d" fill="#ffffff"/>' % (width, height))
    add('<text x="%d" y="34" class="title">%s</text>' % (MARGIN, esc(title)))
    for i, line in enumerate(sub_lines):
        add('<text x="%d" y="%d" class="sub">%s</text>' % (MARGIN, 56 + 17 * i, esc(line)))
    for a, b in edges:
        sx = pos[a][0] + BOX_W // 2
        sy = pos[a][1] + box_height(chips[a])
        tx = pos[b][0] + BOX_W // 2
        ty = pos[b][1]
        add('<path class="edge" d="M%d %d C%d %d %d %d %d %d" marker-end="url(#arrow)"/>'
            % (sx, sy, sx, sy + 30, tx, ty - 30, tx, ty))
    for n in nodes:
        x, top = pos[n]
        h = box_height(chips[n])
        add("<g>")
        add('<rect class="%s" x="%d" y="%d" width="%d" height="%d" rx="7"/>'
            % ("own" if n in own else "ext", x, top, BOX_W, h))
        add('<text x="%d" y="%d" class="fname">%s</text>'
            % (x + PAD, top + 16, esc(os.path.basename(n))))
        for i, chip in enumerate(chips[n]):
            add('<text x="%d" y="%d" class="chip">%s</text>'
                % (x + PAD, top + HEADER + 12 + i * ROW, esc(chip)))
        add("</g>")
    add('<text x="%d" y="%d" class="foot">%s</text>' % (MARGIN, height - 16, esc(footer)))
    add("</svg>")
    return "\n".join(out) + "\n"


def diagram_book():
    known = set(ls_files("src/*.hpp"))
    roots = sorted(p for p in known if p.startswith("src/book/"))
    if not roots:
        return None
    nodes, edges = cpp_graph(roots, known)
    chips = {n: capped(cpp_chips(n)) for n in nodes}
    decls = sum(len(cpp_chips(n)) for n in nodes)
    sub = ["src/book: every header in the folder, the declarations it makes, and the includes",
           "between them. Dashed: a first-party header from outside the folder."]
    footer = ("Generated by scripts/diagrams.sh --write: %d files, %d declarations, %d include edges."
              % (len(nodes), decls, len(edges)))
    return ("book", "The book: source-level structure", sub, nodes, edges, chips,
            set(roots), footer)


def diagram_single(name, root, title, blurb):
    known = set(ls_files("src/*.hpp"))
    if root not in known:
        return None
    nodes, edges = cpp_graph([root], known)
    chips = {n: capped(cpp_chips(n)) for n in nodes}
    decls = sum(len(cpp_chips(n)) for n in nodes)
    sub = [blurb, "Solid: the subsystem header. Dashed: the first-party headers it includes directly."]
    footer = ("Generated by scripts/diagrams.sh --write: %d files, %d declarations, %d include edges."
              % (len(nodes), decls, len(edges)))
    return (name, title, sub, nodes, edges, chips, {root}, footer)


def diagram_studio():
    tracked = set(ls_files("studio/*"))
    missing = [p for p in STUDIO if p not in tracked]
    if missing:
        sys.stderr.write("diagrams: not a tracked studio file: %s\n" % ", ".join(missing))
        return None
    nodes = list(STUDIO)
    edges = studio_edges()
    chips = {n: capped(studio_chips(n)) for n in nodes}
    sub = ["studio/: the job server, its metrics, and the files the page loads.",
           "Edges: Python imports, script and stylesheet tags, quoted file names, and globals used",
           "across scripts. The test files are not part of the picture."]
    footer = ("Generated by scripts/diagrams.sh --write: %d files, %d edges."
              % (len(nodes), len(edges)))
    return ("studio", "The studio: source-level structure", sub, nodes, edges, chips,
            set(nodes), footer)


def main():
    specs = [
        diagram_book(),
        diagram_single("oms", "src/exec/oms.hpp", "The OMS: source-level structure",
                       "src/exec/oms.hpp: the order state machine, the order record, and what it includes."),
        diagram_single("simvenue", "src/exec/sim_venue.hpp", "SimVenue: source-level structure",
                       "src/exec/sim_venue.hpp: the venue model, its fault switches, and what it includes."),
        diagram_studio(),
    ]
    if any(s is None for s in specs):
        return 1
    rendered = {}
    for name, title, sub, nodes, edges, chips, own, footer in specs:
        rendered[name] = render(title, sub, nodes, edges, chips, own, footer)

    if MODE == "--write":
        os.makedirs(OUT, exist_ok=True)
        for name in sorted(rendered):
            with open(path_of(name), "w", encoding="utf-8", newline="\n") as fh:
                fh.write(rendered[name])
        print("diagrams: wrote %d diagrams in %s (%s)"
              % (len(rendered), OUT,
                 ", ".join("%s %d files" % (s[0], len(s[3])) for s in specs)))
        return 0

    stale = []
    for name in sorted(rendered):
        path = path_of(name)
        if not os.path.exists(path):
            stale.append("missing: %s" % path)
        elif read(path) != rendered[name]:
            stale.append("stale: %s" % path)
    for path in sorted(ls_files(OUT + "/*.svg")):
        if os.path.basename(path)[:-4] not in rendered:
            stale.append("no subsystem named %s (remove it, or add it to this script)" % path)
    page = []
    if not os.path.exists(PAGE):
        page.append("missing: %s, the page that shows the diagrams" % PAGE)
    else:
        text = read(PAGE)
        for name in sorted(rendered):
            if "../diagrams/%s.svg" % name not in text:
                page.append("the page does not show ../diagrams/%s.svg" % name)
    if stale or page:
        for line in stale:
            print("diagrams: " + line, file=sys.stderr)
        for line in page:
            print("diagrams: " + line, file=sys.stderr)
        if stale:
            print("diagrams: run scripts/diagrams.sh --write", file=sys.stderr)
        return 1
    print("diagrams: %d diagrams, every file current" % len(rendered))
    return 0


sys.exit(main())
PY
