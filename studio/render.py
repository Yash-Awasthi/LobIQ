"""Markdown to HTML for docs/results, standard library only.

The subset is the one the result documents use: ATX headings, paragraphs, GFM pipe tables,
bullet and ordered lists, fenced code, inline code, bold, links and blockquotes. Every other
character is escaped, so a document cannot inject markup; a link whose scheme is not http,
https or mailto is rendered as its label, never as a url.
"""

import html
import re

FENCE = re.compile(r"^\s*(`{3,}|~{3,})\s*([\w.+-]*)\s*$")
HEADING = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")
BULLET = re.compile(r"^(\s*)[-*+]\s+(.*)$")
ORDERED = re.compile(r"^(\s*)\d+[.)]\s+(.*)$")
RULE = re.compile(r"^\s{0,3}(?:-{3,}|\*{3,}|_{3,})\s*$")
TABLE_SEP = re.compile(r"^\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)+\|?\s*$")
SCHEME = re.compile(r"^([A-Za-z][A-Za-z0-9+.-]*):")
SAFE_SCHEMES = ("http", "https", "mailto")
CODE = re.compile(r"`([^`]+)`")
LINK = re.compile(r"\[([^\]]+)\]\(([^)\s]+)\)")
STRONG = re.compile(r"\*\*([^*]+)\*\*")


def _placeholder(parts, value):
    parts.append(value)
    return "\x00%d\x00" % (len(parts) - 1)


def inline(text):
    """One line of inline markdown: code, links, bold, everything else escaped."""
    parts = []
    text = CODE.sub(lambda m: _placeholder(parts, "<code>" + html.escape(m.group(1), quote=False) + "</code>"), text)
    text = html.escape(text, quote=False)

    def link(m):
        label, url = m.group(1), m.group(2)
        raw = html.unescape(url)
        scheme = SCHEME.match(raw)
        if scheme and scheme.group(1).lower() not in SAFE_SCHEMES:
            return label
        return '<a href="%s">%s</a>' % (html.escape(raw, quote=True), label)

    text = LINK.sub(link, text)
    text = STRONG.sub(r"<strong>\1</strong>", text)
    return re.sub(r"\x00(\d+)\x00", lambda m: parts[int(m.group(1))], text)


def split_row(line):
    """Table cells, split on pipes that are not inside code spans or escaped."""
    s = line.strip()
    if s.startswith("|"):
        s = s[1:]
    if s.endswith("|") and not s.endswith("\\|"):
        s = s[:-1]
    cells, buf, code = [], [], False
    for ch in s:
        if ch == "`":
            code = not code
            buf.append(ch)
        elif ch == "|" and not code:
            cells.append("".join(buf).strip())
            buf = []
        else:
            buf.append(ch)
    cells.append("".join(buf).strip())
    return cells


def is_table(lines, i):
    return i + 1 < len(lines) and "|" in lines[i] and bool(TABLE_SEP.match(lines[i + 1]))


def starts_block(lines, i):
    line = lines[i]
    return bool(FENCE.match(line) or HEADING.match(line) or RULE.match(line)
                or BULLET.match(line) or ORDERED.match(line) or line.lstrip().startswith(">")
                or is_table(lines, i))


def document(src):
    """Markdown source -> an HTML fragment."""
    lines = src.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    out, i = [], 0
    while i < len(lines):
        line = lines[i]
        if not line.strip():
            i += 1
            continue
        m = FENCE.match(line)
        if m:
            fence, lang = m.group(1), m.group(2)
            i += 1
            buf = []
            while i < len(lines) and not lines[i].strip().startswith(fence):
                buf.append(lines[i])
                i += 1
            i += 1  # the closing fence, or past the end
            cls = ' class="language-%s"' % html.escape(lang, quote=True) if lang else ""
            out.append("<pre><code%s>%s</code></pre>" % (cls, html.escape("\n".join(buf), quote=False)))
            continue
        m = HEADING.match(line)
        if m:
            level = len(m.group(1))
            out.append("<h%d>%s</h%d>" % (level, inline(m.group(2)), level))
            i += 1
            continue
        if RULE.match(line):
            out.append("<hr>")
            i += 1
            continue
        if line.lstrip().startswith(">"):
            buf = []
            while i < len(lines) and lines[i].lstrip().startswith(">"):
                buf.append(re.sub(r"^\s*>\s?", "", lines[i]))
                i += 1
            out.append("<blockquote>%s</blockquote>" % document("\n".join(buf)))
            continue
        if is_table(lines, i):
            head = split_row(lines[i])
            i += 2
            body = []
            while i < len(lines) and lines[i].strip() and "|" in lines[i]:
                body.append(split_row(lines[i]))
                i += 1
            out.append("<table><thead><tr>%s</tr></thead><tbody>%s</tbody></table>" % (
                "".join("<th>%s</th>" % inline(c) for c in head),
                "".join("<tr>%s</tr>" % "".join("<td>%s</td>" % inline(c) for c in row) for row in body)))
            continue
        bullet = BULLET.match(line) or ORDERED.match(line)
        if bullet:
            ordered = bool(ORDERED.match(line))
            items, cur = [], None
            while i < len(lines):
                m = (ORDERED if ordered else BULLET).match(lines[i])
                if m:
                    if cur is not None:
                        items.append(cur)
                    cur = [m.group(2)]
                    i += 1
                elif cur is not None and lines[i].strip() and lines[i][:1].isspace() and not starts_block(lines, i):
                    cur.append(lines[i].strip())
                    i += 1
                else:
                    break
            if cur is not None:
                items.append(cur)
            tag = "ol" if ordered else "ul"
            out.append("<%s>%s</%s>" % (tag, "".join("<li>%s</li>" % inline(" ".join(it)) for it in items), tag))
            continue
        buf = []
        while i < len(lines) and lines[i].strip() and not starts_block(lines, i):
            buf.append(lines[i].strip())
            i += 1
        out.append("<p>%s</p>" % inline(" ".join(buf)))
    return "\n".join(out)


def plain(text):
    """Inline markdown -> its text, for titles and summaries."""
    text = CODE.sub(lambda m: m.group(1), text)
    text = LINK.sub(lambda m: m.group(1), text)
    text = STRONG.sub(r"\1", text)
    return re.sub(r"\s+", " ", text).strip()


def title(src):
    for line in src.splitlines():
        if line.startswith("# "):
            return plain(line[2:])
    return ""


def summary(src, limit=180):
    """The first paragraph after the title, on one line."""
    para = []
    for line in src.splitlines()[1:]:
        s = line.strip()
        if not s:
            if para:
                break
            continue
        if s.startswith(("#", "|", "```", "~~~")) or BULLET.match(s) or ORDERED.match(s):
            if para:
                break
            continue
        para.append(s)
    text = plain(" ".join(para))
    return text if len(text) <= limit else text[:limit - 1].rstrip() + "\u2026"
