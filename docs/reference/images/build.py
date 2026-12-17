#!/usr/bin/env python3
"""Draws the explanation pages' figures as connected blocks.

Run from the repository root:  python3 -I docs/reference/images/build.py           writes every SVG next to this file
                               python3 -I docs/reference/images/build.py --check   exits 1 if a checked-in SVG differs

Standard library only. The same input gives the same bytes: no time, no randomness, fixed number formats. Every colour
is a CSS variable with a light and a dark value (prefers-color-scheme), and every figure sits on its own opaque plate,
so it reads on a light or a dark page. A block for a product carries that product's monochrome mark from
brand_marks.json (Simple Icons, CC0-1.0, or Lobe Icons, MIT; docs/reference/brand-icons-provenance.md names each one's
source); any other block carries a symbol drawn for this repository. The rules are in docs/reference/README.md, "How the
drawings are made". Names are roles only: no hostnames, addresses or zone names.

The layout is checked before anything is written, and any problem fails the build, with or without --check: a figure
wider than 1000 px, a title or line that overflows its block, two blocks that overlap, a block that straddles a tray's
border, a connector that crosses a block or a tray's label, a connector's label that touches a block, another label or
another connector, a via elbow whose two ends point different ways, a connector that leaves or enters a block the wrong
way, text below the contrast floor, a text run under 13 px (MIN_TEXT_PX), a retired count, and a drawn brand mark whose
licence is not CC0-1.0, MIT or the owner's own drawing (LICENCES).
"""
import html
import json
import os
import re
import sys

OUT = os.path.dirname(os.path.abspath(__file__))
e = html.escape
FONT = "system-ui,-apple-system,'Segoe UI',Roboto,sans-serif"
MAX_W = 1000

LIGHT = dict(plate="#f5f7fb", tray="#e8eef7", **{"tray-s": "#a3b3cc"}, body="#ffffff", **{"body-s": "#9fb0c8"}, ink="#14213a",
             sub="#475772", **{"glyph-bg": "#e6edf8"}, glyph="#1d3050", casing="#f5f7fb", pill="#ffffff", shadow="#14213a",
             risk="#b3261e", **{"on-risk": "#ffffff"}, net="#0b6fb3", ctl="#a35400", git="#6d3fc7", data="#0a7a54", id="#b81b55",
             gap="#5d6b82")
DARK = dict(plate="#0f1b2d", tray="#16263d", **{"tray-s": "#2c4263"}, body="#1d3050", **{"body-s": "#35507a"}, ink="#f1f5fb",
            sub="#a9bbd4", **{"glyph-bg": "#eef3fa"}, glyph="#16263d", casing="#050b14", pill="#050b14", shadow="#050b14",
            risk="#ff6b6b", **{"on-risk": "#2a0606"}, net="#4cc3ff", ctl="#ffb347", git="#b48cff", data="#5be3b0", id="#ff7a9c",
            gap="#8fa3c2")
CSS = ("\n:root{" + ";".join(f"--{k}:{v}" for k, v in LIGHT.items()) + "}\n@media (prefers-color-scheme: dark){:root{"
       + ";".join(f"--{k}:{v}" for k, v in DARK.items()) + "}}\n")
# Text and its ground, each at 4.5:1 or more in both themes (WCAG AA for normal text).
CONTRAST = [("ink", "body"), ("sub", "body"), ("sub", "tray"), ("sub", "plate"), ("ink", "plate"), ("on-risk", "risk"),
            ("glyph", "glyph-bg")] + [(k, "pill") for k in ("net", "ctl", "git", "data", "id", "gap")]
KINDS = {"net": "network", "ctl": "control", "git": "git", "data": "data and backup", "id": "sign-in", "gap": "no link"}
# Words a figure must never say again: counts that went stale.
RETIRED = ("14 tools", "6 loop graphs", "six graphs", "dry runs only")

# Type sizes, and rough glyph widths of the system font per character, used only to check that text fits.
T_TITLE, T_SUB, T_PILL, T_TRAY, T_LEGEND = 15, 13, 13, 13, 13
W_TITLE, W_SUB, W_PILL, W_TRAY, W_HEAD = 8.4, 6.9, 7.3, 7.6, 6.9
# The floor for every text run in every figure, checked on the drawn SVG.
MIN_TEXT_PX = 13.0
STRIP, TILE, MARK = 8, 28, 16
# The only terms a drawn mark may carry (the owner's GO-LOGOS approval of 2026-12-07, spec 0021): CC0-1.0, MIT, or a
# plain drawing of the owner's own from central-hub-app.
LICENCES = ("CC0-1.0", "MIT", "the owner's own (central-hub-app)")

with open(os.path.join(OUT, "brand_marks.json")) as f:
    MARKS = json.load(f)["marks"]


def glyph(name):
    g = {
        "cloud": '<path d="M14 34h22a8 8 0 0 0 1-16 11 11 0 0 0-21-2 9 9 0 0 0-2 18z"/>',
        "wall": '<path d="M8 12h32v24H8zM8 20h32M8 28h32M20 12v8M32 20v8M20 28v8"/>',
        "wheel": '<path d="M24 7l14 7 4 15-9 12H15L6 29l4-15z"/><circle cx="24" cy="25" r="5"/>',
        "key": '<circle cx="17" cy="24" r="8"/><path d="M25 24h17M36 24v7M42 24v5"/>',
        "branch": '<circle cx="14" cy="12" r="4"/><circle cx="14" cy="36" r="4"/><circle cx="34" cy="18" r="4"/><path d="M14 16v16M34 22c0 8-20 4-20 10"/>',
        "stack": '<rect x="8" y="9" width="32" height="9" rx="2"/><rect x="8" y="21" width="32" height="9" rx="2"/><rect x="8" y="33" width="32" height="9" rx="2"/>',
        "term": '<rect x="6" y="10" width="36" height="28" rx="4"/><path d="M13 20l7 5-7 5M24 31h10"/>',
        "db": '<ellipse cx="24" cy="13" rx="14" ry="5"/><path d="M10 13v22c0 3 6 5 14 5s14-2 14-5V13"/>',
        "user": '<circle cx="24" cy="16" r="7"/><path d="M9 41c1-9 8-13 15-13s14 4 15 13"/>',
        "sync": '<path d="M38 20a14 14 0 0 0-26-4M10 28a14 14 0 0 0 26 4M10 12v6h6M38 36v-6h-6"/>',
        "badge": '<rect x="7" y="11" width="34" height="26" rx="4"/><circle cx="18" cy="24" r="4"/><path d="M26 21h9M26 27h7"/>',
        "gear": '<circle cx="24" cy="24" r="6"/><path d="M24 6v6M24 36v6M6 24h6M36 24h6M11 11l4 4M33 33l4 4M37 11l-4 4M15 33l-4 4"/>',
        "lock": '<rect x="10" y="22" width="28" height="18" rx="3"/><path d="M16 22v-6a8 8 0 0 1 16 0v6"/>',
        "disk": '<rect x="7" y="14" width="34" height="20" rx="4"/><circle cx="33" cy="24" r="3"/><path d="M13 24h10"/>',
        "folder": '<path d="M6 14h13l4 5h19v19H6z"/>',
        "box": '<path d="M24 6l16 8v20l-16 8-16-8V14zM8 14l16 8 16-8M24 22v20"/>',
        "doc": '<path d="M12 6h18l8 8v28H12zM30 6v8h8M18 24h14M18 31h14"/>',
        "browser": '<rect x="6" y="9" width="36" height="30" rx="4"/><path d="M6 17h36M11 13h1M16 13h1M14 26h20M14 32h12"/>',
    }
    return g[name]


def symbol(slug):
    m = MARKS[slug]
    if m.get("stroke"):
        body = f'<path d="{m["d"]}" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>'
    else:
        rule = ' fill-rule="evenodd"' if m.get("evenodd") else ""
        body = f'<path d="{m["d"]}" fill="currentColor"{rule}/>'
    return f'<symbol id="bm-{slug}" viewBox="0 0 24 24">{body}</symbol>'


def use_mark(slug, x, y, colour):
    return f'<use href="#bm-{slug}" x="{x:g}" y="{y:g}" width="{MARK}" height="{MARK}" style="color:var(--{colour})"/>'


def port(n, side, off=0):
    x, y, w, h = n["x"], n["y"], n["w"], n["h"]
    return {"L": (x, y + h / 2 + off), "R": (x + w, y + h / 2 + off), "T": (x + w / 2 + off, y), "B": (x + w / 2 + off, y + h)}[side]


def route(p, sa, q, sb, via=None):
    hz = lambda s: s in "LR"
    if via is not None:
        if hz(sa) and hz(sb):
            return [p, (via, p[1]), (via, q[1]), q]
        if not hz(sa) and not hz(sb):
            return [p, (p[0], via), (q[0], via), q]
        raise ValueError("a via elbow needs two horizontal or two vertical ends")
    if hz(sa) and hz(sb):
        if abs(p[1] - q[1]) < 1:
            return [p, q]
        m = (p[0] + q[0]) / 2
        return [p, (m, p[1]), (m, q[1]), q]
    if not hz(sa) and not hz(sb):
        if abs(p[0] - q[0]) < 1:
            return [p, q]
        m = (p[1] + q[1]) / 2
        return [p, (p[0], m), (q[0], m), q]
    if hz(sa):
        return [p, (q[0], p[1]), q]
    return [p, (p[0], q[1]), q]


def rounded(pts, r=12):
    d = f"M{pts[0][0]:.1f} {pts[0][1]:.1f}"
    for i in range(1, len(pts) - 1):
        (x0, y0), (x1, y1), (x2, y2) = pts[i - 1], pts[i], pts[i + 1]
        l1 = max(abs(x1 - x0) + abs(y1 - y0), 1e-6)
        l2 = max(abs(x2 - x1) + abs(y2 - y1), 1e-6)
        rr = min(r, l1 / 2, l2 / 2)
        d += f" L{x1 - (x1 - x0) / l1 * rr:.1f} {y1 - (y1 - y0) / l1 * rr:.1f} Q{x1:.1f} {y1:.1f} {x1 + (x2 - x1) / l2 * rr:.1f} {y1 + (y2 - y1) / l2 * rr:.1f}"
    return d + f" L{pts[-1][0]:.1f} {pts[-1][1]:.1f}"


def longest(pts):
    return max(range(len(pts) - 1), key=lambda i: abs(pts[i + 1][0] - pts[i][0]) + abs(pts[i + 1][1] - pts[i][1]))


def overlaps(a, b, pad=0):
    return a[0] < b[0] + b[2] + pad and b[0] < a[0] + a[2] + pad and a[1] < b[1] + b[3] + pad and b[1] < a[1] + a[3] + pad


def inside(a, b):
    return b[0] <= a[0] and a[0] + a[2] <= b[0] + b[2] and b[1] <= a[1] and a[1] + a[3] <= b[1] + b[3]


def luminance(hexcol):
    def ch(c):
        c = int(c, 16) / 255
        return c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4
    r, g, b = (ch(hexcol[i:i + 2]) for i in (1, 3, 5))
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(a, b):
    la, lb = sorted((luminance(a), luminance(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)


def badge(cx, cy, n):
    return (f'<circle cx="{cx}" cy="{cy}" r="11" style="fill:var(--risk);stroke:var(--plate)" stroke-width="2"/>'
            f'<text x="{cx}" y="{cy + 4.5}" text-anchor="middle" font-size="13" font-weight="700" style="fill:var(--on-risk)">{n}</text>')


def block_height(lines):
    return 16 + (19 + 17 * (lines - 1) if lines else 0)


def tray_label(k, g):
    """Where a tray's label goes: its mark and words, left or (lr) right, and the rectangle it covers."""
    words = W_TRAY * len(g["label"]) + (MARK + 6 if g.get("b") else 0)
    lx = g["x"] + g["w"] - 14 - words if g.get("lr") else g["x"] + 14
    return lx, (lx - 6, g["y"] + 6, words + 12, 26)


def draw(spec, problems):
    W, H = spec["size"]
    name = spec["file"]
    if W > MAX_W:
        problems.append(f"{name}: {W} px wide, more than {MAX_W}")
    head = spec["sub"].split("|")
    top = 70 + 18 * (len(head) - 1)
    nodes = {k: dict(v, w=v.get("w", 200), h=v.get("h", 64)) for k, v in spec["nodes"].items()}
    groups = spec.get("groups", {})
    boxes = []  # (what, rect) for the layout check
    rects = {}
    for k, g in groups.items():
        nodes[k] = dict(x=g["x"], y=g["y"], w=g["w"], h=g["h"])
        rects[f"tray {k}"] = (g["x"], g["y"], g["w"], g["h"])
        lx, lr = tray_label(k, g)
        boxes.append((f"tray {k} label", lr))
        if lr[0] < g["x"] + 4 or lr[0] + lr[2] > g["x"] + g["w"] - (36 if g.get("badge") else 4):
            problems.append(f"{name}: tray {k}'s label is wider than the tray")
    used = sorted({n["b"] for n in list(spec["nodes"].values()) + list(groups.values()) if n.get("b")})
    if not used:
        problems.append(f"{name}: no block carries a brand mark")
    for slug in used:
        if slug not in MARKS:
            problems.append(f"{name}: no mark {slug!r} in brand_marks.json")
        elif MARKS[slug]["licence"] not in LICENCES:
            problems.append(f"{name}: mark {slug!r} is {MARKS[slug]['licence']}, not CC0-1.0, MIT or a drawing of our own")
    used = [s for s in used if s in MARKS]
    kinds = sorted({ed[4] for ed in spec["edges"]}, key=list(KINDS).index)
    defs = [symbol(s) for s in used]
    defs += [f'<marker id="ah-{kd}" viewBox="0 0 12 12" refX="11" refY="6" markerWidth="12" markerHeight="12" markerUnits="userSpaceOnUse" orient="auto">'
             f'<path d="M0 1L12 6L0 11z" style="fill:var(--{kd})"/></marker>' for kd in kinds if kd != "gap"]
    o = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" font-family="{FONT}" role="img" aria-labelledby="t d">',
         f"<title id=\"t\">{e(spec['title'])}</title><desc id=\"d\">{e(spec['desc'])}</desc>",
         f"<style>{CSS}</style>",
         "<defs>" + "".join(defs) + "</defs>",
         f'<rect width="{W}" height="{H}" rx="18" style="fill:var(--plate)"/>',
         f'<text x="28" y="40" font-size="20" font-weight="700" style="fill:var(--ink)">{e(spec["title"])}</text>']
    if 28 + 11.2 * len(spec["title"]) > W - 28:
        problems.append(f"{name}: the title is wider than the figure")
    for i, line in enumerate(head):
        o.append(f'<text x="28" y="{64 + 18 * i}" font-size="13" style="fill:var(--sub)">{e(line)}</text>')
        if 28 + W_HEAD * len(line) > W - 28:
            problems.append(f"{name}: subtitle line {i + 1} is wider than the figure")
    for k, g in groups.items():
        risk = g.get("risk")
        stroke = "var(--risk)" if risk else "var(--tray-s)"
        dash = "8 5" if risk else "2 7"
        lx, _ = tray_label(k, g)
        o.append(f'<rect x="{g["x"]}" y="{g["y"]}" width="{g["w"]}" height="{g["h"]}" rx="16" style="fill:var(--tray);stroke:{stroke}" stroke-width="2" stroke-dasharray="{dash}" stroke-linecap="round"/>')
        if g.get("b"):
            o.append(use_mark(g["b"], lx, g["y"] + 11, "sub"))
            lx += MARK + 6
        o.append(f'<text x="{lx:g}" y="{g["y"] + 24}" font-size="{T_TRAY}" font-weight="700" style="fill:var(--sub)">{e(g["label"])}</text>')
        if g.get("badge"):
            o.append(badge(g["x"] + g["w"] - 22, g["y"] + 22, g["badge"]))
    labels, pills, runs = [], [], []
    for ed in spec["edges"]:
        a, sa, b, sb, kind, lab = ed[:6]
        opt = ed[6] if len(ed) > 6 else {}
        what = f"{a}->{b}"
        p = port(nodes[a], sa, opt.get("oa", 0))
        q = port(nodes[b], sb, opt.get("ob", 0))
        try:
            pts = route(p, sa, q, sb, opt.get("via"))
        except ValueError as err:
            problems.append(f"{name}: connector {what}: {err}")
            continue
        segs = [(s, t) for s, t in zip(pts, pts[1:]) if abs(t[0] - s[0]) + abs(t[1] - s[1]) > 0.5]
        out = {"L": (-1, 0), "R": (1, 0), "T": (0, -1), "B": (0, 1)}
        (s0, t0), (s1, t1) = segs[0], segs[-1]
        d0 = ((t0[0] - s0[0]) * out[sa][0] + (t0[1] - s0[1]) * out[sa][1])
        d1 = ((t1[0] - s1[0]) * out[sb][0] + (t1[1] - s1[1]) * out[sb][1])
        if d0 <= 0:
            problems.append(f"{name}: connector {what} leaves its {sa} side the wrong way")
        if d1 >= 0:
            problems.append(f"{name}: connector {what} enters its {sb} side the wrong way")
        directed = kind != "gap" and not opt.get("both")
        if directed and abs(t1[0] - s1[0]) + abs(t1[1] - s1[1]) < 20:
            problems.append(f"{name}: connector {what}'s last straight stretch is shorter than its arrowhead")
        runs.append((what, {f"node {a}", f"node {b}"}, pts))
        d = rounded(pts)
        col = f"var(--{kind})"
        if kind == "gap":
            o.append(f'<path d="{d}" fill="none" style="stroke:{col}" stroke-width="3" stroke-dasharray="3 8" stroke-linecap="round"/>')
        else:
            o.append(f'<path d="{d}" fill="none" style="stroke:var(--casing)" stroke-width="8" stroke-linecap="round"/>')
            dash = ' stroke-dasharray="10 7"' if kind == "data" else ""
            o.append(f'<path d="{d}" fill="none" style="stroke:{col}" stroke-width="3.5" stroke-linecap="round"{dash} marker-end="url(#ah-{kind})"/>')
            o.append(f'<circle cx="{pts[0][0]:.1f}" cy="{pts[0][1]:.1f}" r="6" style="fill:var(--casing)"/><circle cx="{pts[0][0]:.1f}" cy="{pts[0][1]:.1f}" r="3.5" style="fill:{col}"/>')
        if lab:
            w = 14 + W_PILL * len(lab)
            if "at" in opt:
                mx, my = opt["at"]
            else:
                i = longest(pts)
                (x0, y0), (x1, y1) = pts[i], pts[i + 1]
                if directed and i == len(pts) - 2:  # keep the label off the arrowhead
                    n = max(abs(x1 - x0) + abs(y1 - y0), 1e-6)
                    x1, y1 = x1 - (x1 - x0) / n * 18, y1 - (y1 - y0) / n * 18
                mx, my = (x0 + x1) / 2, (y0 + y1) / 2
                room = abs(x1 - x0) - w if abs(y1 - y0) < 0.5 else abs(y1 - y0) - 22
                if room < 16:
                    problems.append(f"{name}: label {lab!r} is longer than its connector's straight stretch")
            rect = (mx - w / 2, my - 11, w, 22)
            if directed:
                ux, uy = (t1[0] - s1[0]), (t1[1] - s1[1])
                n = max(abs(ux) + abs(uy), 1e-6)
                bx, by = t1[0] - ux / n * 14, t1[1] - uy / n * 14
                head = (min(bx, t1[0]) - 6, min(by, t1[1]) - 6, abs(t1[0] - bx) + 12, abs(t1[1] - by) + 12)
                if overlaps(rect, head):
                    problems.append(f"{name}: label {lab!r} covers its connector's arrowhead")
            for other, rp, _ in pills:
                if overlaps(rect, rp, 2):
                    problems.append(f"{name}: label {lab!r} overlaps label {other!r}")
            pills.append((lab, rect, what))
            if rect[0] < 4 or rect[0] + rect[2] > W - 4:
                problems.append(f"{name}: label {lab!r} leaves the plate")
            labels.append(f'<rect x="{rect[0]:.1f}" y="{rect[1]:.1f}" width="{w:.1f}" height="22" rx="11" style="fill:var(--pill);stroke:{col}" stroke-width="1.2"/>'
                          f'<text x="{mx:.1f}" y="{my + 4.5:.1f}" text-anchor="middle" font-size="{T_PILL}" font-weight="600" style="fill:{col}">{e(lab)}</text>')
    for k in spec["nodes"]:
        n = nodes[k]
        x, y, w, h = n["x"], n["y"], n["w"], n["h"]
        boxes.append((f"node {k}", (x, y, w, h + 4)))
        rects[f"node {k}"] = (x, y, w, h + 4)
        if x < 8 or y < top + 14 or x + w > W - 8 or y + h + 4 > H - 44:
            problems.append(f"{name}: node {k} leaves the drawing area")
        acc = f"var(--{n.get('kind', 'net')})"
        risk = n.get("risk")
        stroke = "var(--risk)" if risk else "var(--body-s)"
        sw = 3 if risk else 1.5
        dash = ' stroke-dasharray="7 5"' if n.get("planned") else ""
        o.append(f'<g><rect x="{x}" y="{y + 4}" width="{w}" height="{h}" rx="12" style="fill:var(--shadow)" opacity=".22"/>'
                 f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="12" style="fill:var(--body);stroke:{stroke}" stroke-width="{sw}"{dash}/>'
                 f'<path d="M{x} {y + 12}a12 12 0 0 1 12-12h{w - 24}a12 12 0 0 1 12 12v{STRIP - 12}H{x}z" style="fill:{acc}"/>')
        cy = y + STRIP + (h - STRIP) / 2
        o.append(f'<rect x="{x + 10}" y="{cy - TILE / 2:.1f}" width="{TILE}" height="{TILE}" rx="7" style="fill:var(--glyph-bg)"/>')
        if n.get("b"):
            o.append(use_mark(n["b"], x + 10 + (TILE - MARK) / 2, cy - MARK / 2, "glyph"))
        else:
            o.append(f'<g transform="translate({x + 13:.1f} {cy - 11:.1f}) scale(0.458)" fill="none" style="stroke:var(--glyph)" stroke-width="3.6" stroke-linecap="round" stroke-linejoin="round">{glyph(n["glyph"])}</g>')
        tx = x + 10 + TILE + 10
        sub = n.get("s", "").split("|") if n.get("s") else []
        block = block_height(len(sub))
        if block + 12 > h - STRIP:
            problems.append(f"{name}: node {k} has more lines than its height holds")
        y0 = cy - block / 2 + 12
        title = n["t"]
        avail = w - (tx - x) - 8 - (10 if n.get("badge") else 0)
        if W_TITLE * len(title) > avail or any(W_SUB * len(s) > avail for s in sub):
            problems.append(f"{name}: text overflows node {k}")
        o.append(f'<text x="{tx}" y="{y0:.1f}" font-size="{T_TITLE}" font-weight="700" style="fill:var(--ink)">{e(title)}</text>')
        for i, line in enumerate(sub):
            o.append(f'<text x="{tx}" y="{y0 + 19 + i * 17:.1f}" font-size="{T_SUB}" style="fill:var(--sub)">{e(line)}</text>')
        if n.get("badge"):
            o.append(badge(x + w - 4, y + 2, n["badge"]))
        o.append("</g>")
    o += labels
    # Blocks and trays nest or stay apart: a block half in a tray says it is somewhere it is not.
    for k, g in groups.items():
        t = rects[f"tray {k}"]
        for what, r in rects.items():
            if what != f"tray {k}" and overlaps(r, t) and not inside(r, t) and not inside(t, r):
                problems.append(f"{name}: {what} straddles tray {k}'s border")
        if t[0] < 8 or t[1] < top + 14 or t[0] + t[2] > W - 8 or t[1] + t[3] > H - 44:
            problems.append(f"{name}: tray {k} leaves the drawing area")
    for i, (wa, ra) in enumerate(boxes):
        for wb, rb in boxes[i + 1:]:
            if overlaps(ra, rb):
                problems.append(f"{name}: {wa} overlaps {wb}")
        for lab, rp, _ in pills:
            if overlaps(ra, rp):
                problems.append(f"{name}: label {lab!r} overlaps {wa}")
    # A connector may touch only its own two ends: never another block, a tray's label, or another connector's label.
    for what, ends, pts in runs:
        for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
            seg = (min(x0, x1) - 2, min(y0, y1) - 2, abs(x1 - x0) + 4, abs(y1 - y0) + 4)
            for wb, rb in boxes:
                if wb not in ends and overlaps(seg, rb):
                    problems.append(f"{name}: connector {what} crosses {wb}")
            for lab, rp, own in pills:
                if own != what and overlaps(seg, rp):
                    problems.append(f"{name}: connector {what} crosses label {lab!r}")
    lx = 28
    for kd in kinds:
        col = f"var(--{kd})"
        if kd == "gap":
            o.append(f'<path d="M{lx} {H - 26}h30" style="stroke:{col}" stroke-width="3" stroke-linecap="round" stroke-dasharray="3 8"/>')
        else:
            dash = ' stroke-dasharray="10 7"' if kd == "data" else ""
            o.append(f'<path d="M{lx} {H - 26}h30" style="stroke:{col}" stroke-width="3.5"{dash} marker-end="url(#ah-{kd})"/>')
        o.append(f'<text x="{lx + 40}" y="{H - 21}" font-size="{T_LEGEND}" style="fill:var(--sub)">{KINDS[kd]}</text>')
        lx += 64 + W_SUB * len(KINDS[kd])
    if spec.get("legend_risk"):
        o.append(f'<rect x="{lx}" y="{H - 36}" width="26" height="20" rx="5" style="fill:var(--body);stroke:var(--risk)" stroke-width="3"/>'
                 f'<text x="{lx + 34}" y="{H - 21}" font-size="{T_LEGEND}" style="fill:var(--sub)">{e(spec["legend_risk"])}</text>')
        lx += 56 + W_SUB * len(spec["legend_risk"])
    if spec.get("legend_planned"):
        o.append(f'<rect x="{lx}" y="{H - 36}" width="26" height="20" rx="5" fill="none" style="stroke:var(--sub)" stroke-width="1.5" stroke-dasharray="5 4"/>'
                 f'<text x="{lx + 34}" y="{H - 21}" font-size="{T_LEGEND}" style="fill:var(--sub)">{e(spec["legend_planned"])}</text>')
        lx += 56 + W_SUB * len(spec["legend_planned"])
    if lx > W - 20:
        problems.append(f"{name}: the legend is wider than the figure")
    o.append("</svg>")
    svg = "\n".join(o) + "\n"
    sizes = [float(v) for v in re.findall(r'font-size="([0-9.]+)"', svg)]
    small = [v for v in sizes if v < MIN_TEXT_PX]
    if not sizes or small:
        problems.append(f"{name}: {len(small)} text runs under {MIN_TEXT_PX:g} px (smallest {min(sizes or [0]):g} px)")
    for word in RETIRED:
        if word in svg:
            problems.append(f"{name}: says {word!r}, a retired count")
    return svg


def check_contrast(problems):
    for theme, pal in (("light", LIGHT), ("dark", DARK)):
        for fg, bg in CONTRAST:
            r = contrast(pal[fg], pal[bg])
            if r < 4.5:
                problems.append(f"colours: --{fg} on --{bg} is {r:.2f}:1 in the {theme} theme, under 4.5:1")


# ---------------------------------------------------------------- 1. what runs where
OVERVIEW = dict(
    file="lab-overview.svg", title="What runs where", size=(1000, 780),
    sub="One Proxmox host at home holds the firewall, the agent box and the c1 cluster with its apps. A rented VPS sits outside.",
    desc="Blocks: GitHub feeds the agent box, and Argo CD in c1 reads main. The owner's devices reach the remote-access container over the tailnet, then the firewall VM, then the c1 worker. The agent box deploys c1's control plane and builds the dev cluster. c1 is two VMs: the control plane, and the worker that runs Argo CD, Keycloak, OpenBao, Grafana, Jellyfin, Mealie, Home Assistant, ntfy and Central Hub (central-hub-app, hub-mcp, loop-engine and facts-db) on its data disk, which is backed up nightly to the host's backup disk. c1 reaches the VPS app host outside the home on named app ports only.",
    groups={
        "host": dict(x=198, y=96, w=794, h=540, label="Proxmox host: one machine, at home", b="proxmox"),
        "c1": dict(x=404, y=136, w=582, h=484, label="c1: prod Kubernetes, prod VLAN", b="kubernetes"),
        "wk": dict(x=414, y=256, w=562, h=348, label="Worker node: runs every app"),
    },
    nodes={
        "gh": dict(x=14, y=176, w=172, t="GitHub", s="central-hub main", b="github", kind="git"),
        "owner": dict(x=14, y=352, w=172, t="The owner", s="browser, phone", glyph="user"),
        "vps": dict(x=14, y=660, w=172, t="VPS app host", s="Docker Compose", b="docker", kind="ctl"),
        "box": dict(x=212, y=176, w=172, t="Agent box", s="VM: applies code", glyph="term", kind="ctl"),
        "dev": dict(x=212, y=264, w=172, t="Dev cluster", s="built, torn down", b="kubernetes"),
        "ct": dict(x=212, y=352, w=172, t="Remote access", s="subnet router", b="tailscale"),
        "fw": dict(x=212, y=436, w=172, t="Firewall", s="VM: lab DNS", b="opnsense"),
        "hdd": dict(x=212, y=524, w=172, t="Backup disk", s="VM and restic", glyph="disk", kind="data"),
        "cp": dict(x=424, y=176, w=354, t="Control plane", s="one VM: API server, etcd", b="kubernetes"),
        "kc": dict(x=424, y=296, w=174, t="Keycloak", s="signs people in", b="keycloak", kind="id"),
        "argo": dict(x=792, y=296, w=174, t="Argo CD", s="installs apps", b="argocd", kind="git"),
        "bao": dict(x=608, y=296, w=174, t="OpenBao", s="secrets store", b="openbao", kind="id"),
        "gf": dict(x=424, y=372, w=174, t="Grafana", s="dashboards", b="grafana"),
        "jf": dict(x=608, y=372, w=174, t="Jellyfin", s="media", b="jellyfin"),
        "ml": dict(x=792, y=372, w=174, t="Mealie", s="recipes", b="mealie"),
        "ha": dict(x=424, y=448, w=174, t="Home Assistant", s="home", b="homeassistant"),
        "nt": dict(x=608, y=448, w=174, t="ntfy", s="alerts to phone", b="ntfy"),
        "disk": dict(x=424, y=524, w=174, t="Data disk", s="each app's volume", glyph="disk", kind="data"),
        "hub": dict(x=608, y=524, w=358, t="Central Hub", s="app, hub-mcp, loop-engine, facts-db", glyph="doc"),
    },
    edges=[
        ("gh", "R", "box", "L", "git", "", {}),
        ("gh", "T", "argo", "T", "git", "Argo CD reads main", {"via": 84}),
        ("owner", "R", "ct", "L", "net", "", {}),
        ("ct", "B", "fw", "T", "net", "", {}),
        ("fw", "R", "wk", "L", "net", "", {"ob": 38}),
        ("box", "R", "cp", "L", "ctl", "", {}),
        ("box", "B", "dev", "T", "ctl", "", {}),
        ("disk", "L", "hdd", "R", "data", "", {}),
        ("c1", "B", "vps", "R", "net", "c1 to the VPS: app ports only", {"oa": -150}),
    ],
)

# ---------------------------------------------------------------- 2. the whole lab, and where one failure stops a lot
WHOLE = dict(
    file="whole-lab.svg", title="Where one failure stops a lot", size=(1000, 716),
    sub="The lab's connections. The four parts that have no second copy are outlined in red and numbered as on the page.",
    desc="The same lab as connected blocks. Four parts are marked as having no second copy: 1 the one Proxmox host, 2 the worker's data disk, 3 the backup HDD in the same machine, 4 c1's single control plane. The owner reaches the remote-access container over the tailnet, then the firewall, then prod. GitHub feeds the agent box, which applies changes to prod, builds the dev cluster through the Proxmox API, Ansible and OpenTofu, and sets up the VPS app host outside the home.",
    legend_risk="no second copy today",
    groups={
        "host": dict(x=198, y=96, w=794, h=572, label="Proxmox host", b="proxmox", risk=True, badge=1),
        "prod": dict(x=412, y=136, w=572, h=296, label="c1, prod VLAN", b="kubernetes"),
        "devv": dict(x=412, y=452, w=572, h=200, label="dev VLAN"),
    },
    nodes={
        "owner": dict(x=14, y=176, w=172, t="The owner", s="from anywhere", glyph="user"),
        "gh": dict(x=14, y=492, w=172, t="GitHub", s="central-hub main", b="github", kind="git"),
        "vps": dict(x=14, y=588, w=172, t="VPS app host", s="Docker Compose", b="docker", kind="ctl"),
        "ct": dict(x=212, y=176, w=172, t="Remote access", s="container", b="tailscale"),
        "fw": dict(x=212, y=264, w=172, t="Firewall", s="OPNsense VM", b="opnsense"),
        "hdd": dict(x=212, y=352, w=172, t="Backup HDD", s="same machine", glyph="disk", kind="data", risk=True, badge=3),
        "box": dict(x=212, y=492, w=172, t="Agent box", s="applies changes", glyph="term", kind="ctl"),
        "cp": dict(x=432, y=176, w=532, t="c1 control plane", s="one VM: API server, etcd", b="kubernetes", risk=True, badge=4),
        "wk": dict(x=432, y=264, w=532, t="c1 worker", s="runs the apps", b="containerd"),
        "disk": dict(x=432, y=352, w=532, t="Worker data disk", s="every app's volume", glyph="disk", kind="data", risk=True, badge=2),
        "dev": dict(x=432, y=492, w=532, t="Dev cluster", s="built, filled from backup, torn down", b="kubernetes"),
        "ci": dict(x=432, y=572, w=532, t="CI runner and desktop", s="two VMs, no lab keys", glyph="term"),
    },
    edges=[
        ("owner", "R", "ct", "L", "net", "", {}),
        ("ct", "B", "fw", "T", "net", "", {}),
        ("fw", "R", "wk", "L", "net", "", {}),
        ("gh", "R", "box", "L", "git", "", {}),
        ("box", "R", "dev", "L", "ctl", "", {}),
        ("box", "R", "prod", "L", "ctl", "", {"oa": -14, "ob": 128, "via": 390}),
        ("disk", "L", "hdd", "R", "data", "", {}),
        ("box", "B", "vps", "R", "ctl", "", {}),
    ],
)

# ---------------------------------------------------------------- 3. what c1 is made of
C1PARTS = dict(
    file="c1-parts.svg", title="What c1 is made of", size=(1000, 640),
    sub="Two VMs on the Proxmox host. The control plane runs the cluster; the worker runs the apps in pods, grouped by namespace.",
    desc="A person or agent reaches the control plane's API server, which keeps the cluster's state in etcd. The scheduler, the controller-manager and the control plane's own kubelet watch the API server. On the worker VM, the kubelet and containerd watch the API server and start pods in the media, logging and monitoring namespaces: Jellyfin, Loki and Grafana. Each pod keeps its volume on the worker's data disk.",
    groups={
        "cpv": dict(x=190, y=96, w=274, h=496, label="Control-plane VM", b="proxmox"),
        "wkv": dict(x=484, y=96, w=502, h=496, label="Worker VM", b="proxmox"),
        "nsm": dict(x=500, y=236, w=150, h=148, label="media"),
        "nsl": dict(x=660, y=236, w=150, h=148, label="logging"),
        "nso": dict(x=820, y=236, w=150, h=148, label="monitoring"),
    },
    nodes={
        "you": dict(x=14, y=136, w=162, h=76, t="Caller", s="person or agent|e.g. kubectl", glyph="user"),
        "api": dict(x=226, y=136, w=226, t="API server", s="the front door", b="kubernetes"),
        "etcd": dict(x=226, y=228, w=226, t="etcd", s="the cluster's memory", b="etcd", kind="data"),
        "sch": dict(x=226, y=316, w=226, t="Scheduler", s="picks a node per pod", glyph="stack"),
        "cm": dict(x=226, y=404, w=226, t="Controller-manager", s="matches what was asked", glyph="sync"),
        "kcp": dict(x=226, y=496, w=226, t="kubelet, containerd", s="its own pods", b="containerd"),
        "kw": dict(x=500, y=136, w=470, t="kubelet and containerd", s="start and watch the pods", b="containerd"),
        "j": dict(x=508, y=286, w=134, t="Jellyfin", s="pod", b="jellyfin"),
        "l": dict(x=668, y=286, w=134, t="Loki", s="pod", glyph="doc"),
        "g": dict(x=828, y=286, w=134, t="Grafana", s="pod", b="grafana"),
        "disk": dict(x=500, y=496, w=470, t="Data disk", s="a plain folder per volume", glyph="disk", kind="data"),
    },
    edges=[
        ("you", "R", "api", "L", "ctl", "", {"ob": -14, "oa": -20}),
        ("api", "B", "etcd", "T", "data", "", {}),
        ("sch", "L", "api", "L", "ctl", "", {"via": 200, "ob": 12}),
        ("cm", "L", "api", "L", "ctl", "", {"via": 200, "ob": 12}),
        ("kcp", "L", "api", "L", "ctl", "", {"via": 200, "ob": 12}),
        ("kw", "L", "api", "R", "ctl", "", {}),
        ("kw", "B", "nsm", "T", "net", "", {"oa": -130, "ob": 30}),
        ("kw", "B", "nsl", "T", "net", "", {"oa": 30, "ob": 30}),
        ("kw", "B", "nso", "T", "net", "", {"oa": 190, "ob": 30}),
        ("j", "B", "disk", "T", "data", "", {"ob": -160}),
        ("l", "B", "disk", "T", "data", "", {"ob": 0}),
        ("g", "B", "disk", "T", "data", "", {"ob": 160}),
    ],
)

# ---------------------------------------------------------------- 4. how c1 keeps its data
DATA = dict(
    file="c1-data.svg", title="How c1 keeps its data", size=(1000, 708),
    sub="An app asks for a volume. The volume is a plain folder on the worker's data disk. Copies are the backups.",
    desc="In Kubernetes a pod mounts a claim. The claim names the default StorageClass, local-path, whose Local Path Provisioner makes a volume and binds it to the claim. The volume is a folder on the worker VM's ext4 filesystem, which is the Proxmox VM disk mounted as the c1 data folder. Nightly Proxmox backups of the VM and restic snapshots of every folder protect the data.",
    groups={
        "k8s": dict(x=14, y=96, w=972, h=252, label="Kubernetes objects", b="kubernetes"),
        "px": dict(x=14, y=372, w=220, h=170, label="Proxmox host", b="proxmox"),
        "wkv": dict(x=254, y=372, w=732, h=170, label="Worker VM"),
        "fs": dict(x=270, y=408, w=700, h=118, label="ext4 filesystem: the c1 data folder", lr=True),
    },
    nodes={
        "pod": dict(x=30, y=136, w=200, t="Pod", s="mounts the claim", glyph="box"),
        "pvc": dict(x=330, y=136, w=210, t="Claim (PVC)", s="'I need 10 GiB'", glyph="doc"),
        "sc": dict(x=640, y=136, w=270, t="StorageClass", s="local-path, the default|keeps the folder (Retain)", glyph="stack", h=76),
        "pv": dict(x=330, y=268, w=210, t="Volume (PV)", s="bound to the claim", glyph="disk", kind="data"),
        "prov": dict(x=640, y=262, w=270, t="Provisioner", s="Local Path: a folder|for each new claim", glyph="gear", h=76),
        "vd": dict(x=30, y=432, w=188, h=76, t="VM disk", s="the worker's|data disk", glyph="disk", kind="data"),
        "f2": dict(x=340, y=448, w=190, t="Folder", s="media/config", glyph="folder", kind="data"),
        "f1": dict(x=570, y=448, w=200, t="Folder", s="monitoring/grafana", glyph="folder", kind="data"),
        "bk": dict(x=254, y=576, w=732, t="Backups", s="nightly Proxmox backup of the VM|restic snapshots of every folder, weekly restore test", glyph="db", kind="data", h=76),
    },
    edges=[
        ("pod", "R", "pvc", "L", "net", "mounts", {}),
        ("pvc", "B", "pv", "T", "net", "bound", {}),
        ("pvc", "R", "sc", "L", "net", "", {"ob": -6}),
        ("sc", "B", "prov", "T", "net", "", {}),
        ("prov", "L", "pv", "R", "net", "makes", {}),
        ("pv", "B", "f2", "T", "data", "is a folder", {}),
        ("vd", "R", "fs", "L", "data", "", {"ob": 3}),
        ("fs", "B", "bk", "T", "data", "", {"oa": 250, "ob": 250}),
    ],
)

# ---------------------------------------------------------------- 5. Argo CD and Ansible
ARGO = dict(
    file="argo-ansible.svg", title="When Argo CD takes over from Ansible", size=(1000, 800),
    sub="A c1 build runs in three parts: Ansible builds what Argo CD stands on, Argo CD installs every app,|and Ansible finishes from outside.",
    desc="Part 1, Ansible and OpenTofu: vms, cluster, storage, gitops. Part 2, Argo CD: the root Application, one child Application per app, auto-sync. Part 3, Ansible: gateway, certs, identity, ui, checks. Below, an app moves from an Ansible role to Argo CD in five steps.",
    groups={
        "p1": dict(x=14, y=114, w=972, h=128, label="1. Ansible and OpenTofu build the base", b="ansible"),
        "p2": dict(x=14, y=282, w=972, h=128, label="2. Argo CD installs and keeps every app", b="argocd", lr=True),
        "p3": dict(x=14, y=450, w=972, h=128, label="3. Ansible finishes from outside", b="ansible", lr=True),
        "mv": dict(x=14, y=610, w=972, h=128, label="How one app moves from Ansible to Argo CD"),
    },
    nodes={
        "vms": dict(x=30, y=152, w=214, h=76, t="vms", s="OpenTofu makes|the node VMs", b="opentofu", kind="ctl"),
        "cl": dict(x=270, y=152, w=214, h=76, t="cluster", s="kubeadm, Cilium,|nodes join", b="kubernetes", kind="ctl"),
        "st": dict(x=510, y=152, w=214, h=76, t="storage", s="formats and mounts|the data disk", glyph="disk", kind="ctl"),
        "go": dict(x=750, y=152, w=220, h=76, t="gitops", s="installs Argo CD,|makes root app c1", b="argocd", kind="ctl"),
        "root": dict(x=30, y=320, w=240, h=76, t="Root Application c1", s="reads the c1 folder|on main", b="github", kind="git"),
        "kids": dict(x=310, y=320, w=330, h=76, t="One child per app", s="local-path, cert-manager, gateway,|monitoring, logging, Jellyfin...", b="argocd", kind="git"),
        "sync": dict(x=680, y=320, w=180, h=76, t="Auto-sync", s="each app is put|back to git", glyph="sync", kind="git"),
        "gw": dict(x=30, y=488, w=172, h=76, t="gateway", s="checks that the|Gateway answers", b="cilium", kind="ctl"),
        "ce": dict(x=222, y=488, w=172, h=76, t="certs", s="the lab's|certificates", glyph="badge", kind="ctl"),
        "id": dict(x=414, y=488, w=172, h=76, t="identity", s="Keycloak", b="keycloak", kind="ctl"),
        "ui": dict(x=606, y=488, w=172, h=76, t="ui", s="Argo CD's page|and sign-in", glyph="browser", kind="ctl"),
        "ck": dict(x=798, y=488, w=172, h=76, t="checks", s="the run's final|checks", glyph="gear", kind="ctl"),
        "m1": dict(x=30, y=648, w=172, h=76, t="Ansible role", s="applies the app", b="ansible", kind="ctl"),
        "m2": dict(x=222, y=648, w=172, h=76, t="Put in git", s="hosts/kubernetes|/home/c1/apps", b="github", kind="git"),
        "m3": dict(x=414, y=648, w=172, h=76, t="Hand sync", s="once; the diff|is labels only", b="argocd", kind="git"),
        "m4": dict(x=606, y=648, w=172, h=76, t="Auto-sync on", s="Argo CD keeps it", b="argocd", kind="git"),
        "m5": dict(x=798, y=648, w=172, h=76, t="Role switch", s="*_by_argocd|= true", b="ansible", kind="ctl"),
    },
    edges=[
        ("vms", "R", "cl", "L", "ctl", "", {}), ("cl", "R", "st", "L", "ctl", "", {}), ("st", "R", "go", "L", "ctl", "", {}),
        ("root", "R", "kids", "L", "git", "", {}), ("kids", "R", "sync", "L", "git", "", {}),
        ("gw", "R", "ce", "L", "ctl", "", {}), ("ce", "R", "id", "L", "ctl", "", {}), ("id", "R", "ui", "L", "ctl", "", {}), ("ui", "R", "ck", "L", "ctl", "", {}),
        ("go", "B", "root", "T", "ctl", "Argo CD is up", {"via": 262, "at": (500, 262)}),
        ("sync", "B", "gw", "T", "git", "apps are in", {"via": 430, "at": (500, 430)}),
        ("m1", "R", "m2", "L", "ctl", "", {}), ("m2", "R", "m3", "L", "git", "", {}), ("m3", "R", "m4", "L", "git", "", {}), ("m4", "R", "m5", "L", "git", "", {}),
    ],
)

# ---------------------------------------------------------------- 6. Keycloak realms
KC = dict(
    file="keycloak-realms.svg", title="How Keycloak's realms are laid out", size=(1000, 768),
    sub="Each environment has its own Keycloak. Each has one realm for people and apps, with a client for every app.",
    desc="Prod's Keycloak has a master realm for break-glass admin and the lab realm with users, the groups lab-admins and lab-viewers, and clients for Grafana, Argo CD, Jellyfin, Proxmox, OPNsense, OpenBao, the Central Hub app, Mealie and Home Assistant. Dev's Keycloak has its own master and lab realm. Nothing is shared between them.",
    groups={
        "prod": dict(x=14, y=96, w=972, h=398, label="prod: c1 and its Keycloak", b="keycloak"),
        "rl": dict(x=256, y=136, w=714, h=342, label="realm lab (becomes home): one sign-in for every app"),
        "dev": dict(x=14, y=534, w=972, h=184, label="dev: its own cluster and Keycloak", b="keycloak"),
        "rd": dict(x=256, y=574, w=714, h=128, label="realm lab (becomes home)"),
    },
    nodes={
        "pm": dict(x=30, y=176, w=210, h=84, t="master realm", s="Keycloak's own admin|break-glass only", glyph="lock", kind="id"),
        "pu": dict(x=272, y=176, w=682, h=76, t="Users and groups", s="lab-admins, lab-viewers|one-time-code seed for each admin", glyph="user", kind="id"),
        "c1": dict(x=272, y=264, w=220, h=58, t="Grafana", b="grafana", kind="id"),
        "c2": dict(x=504, y=264, w=220, h=58, t="Argo CD", s="and its CLI", b="argocd", kind="id"),
        "c3": dict(x=736, y=264, w=218, h=58, t="Jellyfin", b="jellyfin", kind="id"),
        "c4": dict(x=272, y=334, w=220, h=58, t="Proxmox", b="proxmox", kind="id"),
        "c5": dict(x=504, y=334, w=220, h=58, t="OPNsense", b="opnsense", kind="id"),
        "c6": dict(x=736, y=334, w=218, h=58, t="OpenBao", b="openbao", kind="id"),
        "c7": dict(x=272, y=404, w=220, h=58, t="Central Hub", s="the web app", glyph="doc", kind="id"),
        "c8": dict(x=504, y=404, w=220, h=58, t="Mealie", b="mealie", kind="id"),
        "c9": dict(x=736, y=404, w=218, h=58, t="Home Assistant", b="homeassistant", kind="id"),
        "dm": dict(x=30, y=614, w=210, h=76, t="master realm", s="break-glass only", glyph="lock", kind="id"),
        "du": dict(x=272, y=614, w=420, h=72, t="Dev users", s="its own identity.env and its own secrets", glyph="user", kind="id"),
    },
    edges=[
        ("prod", "B", "dev", "T", "gap", "none shared", {}),
    ],
)

# ---------------------------------------------------------------- 7. the Central Hub shared runtime on c1
# The counts follow central-hub-app at the commit c1 runs (apps/central-hub-app, hub-mcp and loop-engine pin it):
# hub-mcp registers 39 tools (25 read, 14 admin-gated), loop-engine ships 19 loop definitions (12 delivery, 7 operational),
# the web app has 14 pages, and its /dictionary has 2,449 cards (1,453 words and 996 PDF terms).
RUNTIME = dict(
    file="central-hub-runtime.svg", title="The Central Hub shared runtime on c1", size=(1000, 1166),
    sub="Front ends hold no state. Each request comes in through one Gateway, signs in at Keycloak, and reaches|three apps that keep everything in facts-db. Models and Paperclip are on the VPS, through vps-egress.",
    desc="Front ends that hold no state: Antigravity, Claude Code and Codex CLI as MCP clients of hub-mcp, and a browser on the owner's devices. Claude.ai and Discord are not connected yet. They reach c1 over HTTPS through the Cilium Gateway, and Keycloak signs callers in with OIDC. Inside c1 the shared runtime is central-hub-app, the Command Center with 14 pages (/, /runs, /loops, /work, /facts, /agents, /chat, /connect, /harness, /studio, /systems including ?view=capabilities, /notebook, /dictionary and /profile) and a /dictionary of 2,449 cards (1,453 words and 996 PDF terms); hub-mcp, an MCP server with 39 tools, 25 that read and 14 admin-gated (plus opt-in synergy tools enabled on c1); and loop-engine, which runs 19 loop definitions (12 delivery and 7 operational) behind fail-closed guards, with live runs on and gated. Both the app and hub-mcp call loop-engine for loop control. All three keep their data in facts-db: PostgreSQL 16 with the bi-temporal fact graph and the append-only schema loop. Argo CD syncs every app from central-hub main on GitHub, and OpenBao with External Secrets gives each app its secrets. loop-engine reaches OmniRoute (which runs side-by-side with Manifest) and Paperclip on the VPS through vps-egress, on named app ports only.",
    legend_planned="not connected yet",
    groups={
        "fe": dict(x=14, y=114, w=972, h=136, label="Front ends: no state of their own"),
        "c1": dict(x=14, y=290, w=972, h=674, label="c1: prod Kubernetes", b="kubernetes", lr=True),
        "rt": dict(x=250, y=330, w=720, h=474, label="Central Hub shared runtime"),
        "vps": dict(x=560, y=1000, w=426, h=116, label="VPS: Docker Compose, no lab reach", b="docker"),
    },
    nodes={
        "ag": dict(x=30, y=154, w=150, h=76, t="Antigravity", s="agent IDE|MCP client", glyph="term", kind="ctl"),
        "cc": dict(x=190, y=154, w=150, h=76, t="Claude Code", s="CLI agent|MCP client", b="claude", kind="ctl"),
        "cx": dict(x=350, y=154, w=150, h=76, t="Codex CLI", s="CLI agent|MCP client", b="codex", kind="ctl"),
        "web": dict(x=510, y=154, w=150, h=76, t="Browser", s="the owner's|devices", glyph="browser"),
        "cai": dict(x=670, y=154, w=150, h=76, t="Claude.ai", s="cloud: not on|the tailnet", b="anthropic", planned=True),
        "dc": dict(x=830, y=154, w=140, h=76, t="Discord", s="chat|not built", b="discord", planned=True),
        "gw": dict(x=30, y=370, w=200, h=84, t="Cilium Gateway", s="Gateway API|HTTPS routes", b="cilium"),
        "kc": dict(x=30, y=724, w=200, h=84, t="Keycloak", s="OIDC sign-in|realm lab", b="keycloak", kind="id"),
        "app": dict(x=261, y=370, w=340, h=110, t="central-hub-app", s="14 pages: / · /runs · /loops · /work|/facts · /agents · /chat · /connect|/harness · /studio · /systems · /notebook|/dictionary (2,449 cards) · /profile", glyph="browser"),
        "le": dict(x=266, y=548, w=330, h=92, t="loop-engine", s="19 loop definitions: 12 delivery,|7 operational; live runs on, gated,|behind fail-closed guards", glyph="sync", kind="ctl"),
        "mcp": dict(x=266, y=708, w=330, h=76, t="hub-mcp", s="39 MCP tools: 25 read, 14 admin-gated", b="mcp"),
        "db": dict(x=730, y=519, w=224, h=150, t="facts-db", s="PostgreSQL 16|bi-temporal fact graph|append-only schema loop", b="postgres", kind="data"),
        "argo": dict(x=266, y=872, w=260, h=76, t="Argo CD", s="GitOps: syncs every app|from central-hub main", b="argocd", kind="git"),
        "bao": dict(x=546, y=872, w=260, h=76, t="OpenBao", s="with External Secrets:|each app's secrets", b="openbao", kind="id"),
        "gh": dict(x=266, y=1016, w=260, h=76, t="GitHub", s="central-hub main|app code at pinned commits", b="github", kind="git"),
        "omni": dict(x=576, y=1036, w=190, h=64, t="OmniRoute", s="+ Manifest routers", b="omniroute", kind="ctl"),
        "pc": dict(x=780, y=1036, w=190, h=64, t="Paperclip", s="agent work board", b="paperclip", kind="ctl"),
    },
    edges=[
        ("fe", "B", "gw", "T", "net", "HTTPS", {"oa": -370}),
        ("gw", "R", "app", "L", "net", "", {"ob": -13}),
        ("gw", "R", "mcp", "L", "net", "/mcp", {"oa": 20, "via": 242}),
        ("kc", "R", "rt", "L", "id", "", {"ob": 199}),
        ("app", "B", "le", "T", "ctl", "loop control", {}),
        ("mcp", "T", "le", "B", "ctl", "loop control", {}),
        ("app", "R", "db", "L", "data", "reads facts", {"ob": -40}),
        ("le", "R", "db", "L", "data", "checkpoints", {"ob": 0, "oa": 0}),
        ("mcp", "R", "db", "L", "data", "reads graph", {"ob": 40}),
        ("gh", "T", "argo", "B", "git", "reads main", {}),
        ("argo", "T", "rt", "B", "git", "syncs", {"ob": -214}),
        ("bao", "T", "rt", "B", "id", "secrets", {"ob": 66}),
        ("rt", "B", "vps", "T", "ctl", "vps-egress", {"oa": 290, "ob": 127}),
    ],
)

FIGURES = [OVERVIEW, WHOLE, C1PARTS, DATA, ARGO, KC, RUNTIME]


def main(argv):
    check = argv[1:] == ["--check"]
    if argv[1:] and not check:
        print("usage: build.py [--check]", file=sys.stderr)
        return 2
    problems, stale = [], []
    check_contrast(problems)
    drawn = [(spec["file"], draw(spec, problems).encode("utf-8")) for spec in FIGURES]
    for file, svg in drawn:
        path = os.path.join(OUT, file)
        if check:
            try:
                with open(path, "rb") as f:
                    same = f.read() == svg
            except FileNotFoundError:
                same = False
            if not same:
                stale.append(file)
        elif not problems:
            with open(path, "wb") as f:
                f.write(svg)
            print("wrote", file)
    known = {spec["file"] for spec in FIGURES}
    stray = sorted(f for f in os.listdir(OUT) if f.endswith(".svg") and f not in known)
    for p in problems:
        print("layout:", p, file=sys.stderr)
    for f in stale:
        print(f"differs: {f}; run python3 -I docs/reference/images/build.py and commit the result", file=sys.stderr)
    for f in stray:
        print(f"not drawn by build.py: {f}", file=sys.stderr)
    if problems or stale or stray:
        return 1
    if check:
        print(f"images: {len(FIGURES)} SVGs match build.py")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
