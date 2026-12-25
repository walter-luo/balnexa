#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Draws the pictures of two PWA styles, so that their origin is this file and nothing else.

  python3 tools/pwa/draw_pictures.py OUT_DIR

writes town.svg, harvest.svg, lake.svg (style "town") and engraving.svg (style "print"). The three coloured pictures are then
rendered at 1200 x 560 and stored as WebP in apps/pwa/public/app/img (docs/v2/PWA_Pictures_and_Details.md). Same input, same output:
the random numbers have a fixed seed.
"""
import math
import random
import sys
from pathlib import Path

W, H = 1200, 560


def tag(name, body="", **a):
    s = "".join(f' {k.replace("_", "-")}="{v}"' for k, v in a.items())
    return f"<{name}{s}>{body}</{name}>" if body else f"<{name}{s}/>"


def f(x):
    return f"{x:.1f}".rstrip("0").rstrip(".")


def rect(x, y, w, h, fill, **a):
    return tag("rect", x=f(x), y=f(y), width=f(w), height=f(h), fill=fill, **a)


def poly(pts, fill, **a):
    return tag("path", d="M" + "L".join(f"{f(x)} {f(y)}" for x, y in pts) + "z", fill=fill, **a)


def circle(x, y, r, fill, **a):
    return tag("circle", cx=f(x), cy=f(y), r=f(r), fill=fill, **a)


DEFS = """<defs><linearGradient id="sky" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#1c3f5e"/><stop offset=".45" stop-color="#5c7f92"/>
<stop offset=".78" stop-color="#f0b46a"/><stop offset="1" stop-color="#f7d79a"/></linearGradient>
<linearGradient id="lake" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#e9b877"/><stop offset=".35" stop-color="#4f7c8c"/><stop offset="1" stop-color="#17384a"/></linearGradient>
<linearGradient id="field" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#d9a441"/><stop offset="1" stop-color="#8a5a1c"/></linearGradient>
<linearGradient id="grass" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#6f8a3c"/><stop offset="1" stop-color="#2f4a24"/></linearGradient>
<radialGradient id="sun"><stop offset="0" stop-color="#fff3cf"/><stop offset=".25" stop-color="#ffd98a" stop-opacity=".9"/><stop offset="1" stop-color="#ffd98a" stop-opacity="0"/></radialGradient></defs>"""
LEAF = [("#8c2f1b", "#c4502a", "#e5803a"), ("#9a5a12", "#d18a22", "#f0b840"), ("#7a2420", "#b03a2c", "#d9634a"), ("#4d5f22", "#7c8d34", "#a9b04c")]


def cloud(r, x, y, s):
    out = []
    for dy, col in ((7, "#c98f6b"), (0, "#fbe3bb")):
        r2 = random.Random(int(x * 7 + y))
        for i in range(9):
            t = i / 8
            out.append(circle(x + (t - .5) * 3.4 * s, y + dy - math.sin(t * math.pi) * s * .45 + r2.uniform(-.08, .08) * s, s * (.3 + .32 * math.sin(t * math.pi)), col, opacity=".85"))
    return "".join(out)


def hills(y, col, a, b):
    pts = [(0, H)] + [(x, y + math.sin(x / a) * b + math.sin(x / (a * .37) + 2) * b * .4) for x in range(0, W + 20, 20)] + [(W, H)]
    return poly(pts, col)


def tree(r, x, y, s, pal):
    dark, mid, light = pal
    o = [tag("path", d=f"M{f(x - s * .05)} {f(y)}L{f(x - s * .03)} {f(y - s * .6)}h{f(s * .06)}L{f(x + s * .06)} {f(y)}z", fill="#3a2418")]
    for col, k, dx, dy, n in ((dark, .27, 0, 0, 13), (mid, .2, -.05, -.06, 13), (light, .11, -.1, -.13, 12)):
        for i in range(n):
            a, d = r.uniform(0, 2 * math.pi), math.sqrt(r.random()) * .3
            o.append(circle(x + (math.cos(a) * d + dx) * s, y - s * .72 + (math.sin(a) * d * .95 + dy) * s, s * k * r.uniform(.6, 1), col))
    return "".join(o)


def window(x, y, w, h, lit=True):
    g = "#ffdf8c" if lit else "#35505a"
    return rect(x - 2, y - 2, w + 4, h + 4, "#fff4dc") + rect(x, y, w, h, g) + rect(x + w / 2 - .8, y, 1.6, h, "#fff4dc") + rect(x, y + h / 2 - .8, w, 1.6, "#fff4dc")


def house(x, y, w, h, wall, roof, floors=2, bays=3, gable=False):
    rh = h * (.55 if gable else .34)
    o = [rect(x, y - h, w, h, wall), rect(x + w * .8, y - h, w * .2, h, "#000", opacity=".13")]
    for i in range(1, int(h // 7)):
        o.append(rect(x, y - i * 7, w, .8, "#000", opacity=".1"))
    top = [(x - 8, y - h), (x + w / 2, y - h - rh), (x + w + 8, y - h)] if gable else [(x - 8, y - h), (x + w * .14, y - h - rh), (x + w * .86, y - h - rh), (x + w + 8, y - h)]
    o += [rect(x + w * .7, y - h - rh * 1.25, w * .09, rh, "#6d3527"), poly(top, roof), rect(x - 8, y - h - 2, w + 16, 5, "#fff4dc")]
    fh, bw = h / floors, w / bays
    for fl in range(floors):
        for b in range(bays):
            cx, cy = x + bw * (b + .5), y - h + fh * fl + fh * .3
            if fl == floors - 1 and b == bays // 2:
                o += [rect(cx - bw * .2 - 2, y - fh * .68, bw * .4 + 4, fh * .68, "#fff4dc"), rect(cx - bw * .2, y - fh * .65, bw * .4, fh * .65, "#7a2e1f")]
            else:
                o.append(window(cx - bw * .19, cy, bw * .38, fh * .45, (fl + b) % 4 != 1))
    if gable:
        o.append(circle(x + w / 2, y - h - rh * .38, w * .07, "#ffdf8c", stroke="#fff4dc", stroke_width=2))
    return "".join(o)


def church(x, y, s):
    o = [rect(x, y - s * .5, s * .9, s * .5, "#efe2c4"), poly([(x - 6, y - s * .5), (x + s * .1, y - s * .8), (x + s * .9, y - s * .8), (x + s * .98, y - s * .5)], "#5b6b76"),
         rect(x - s * .16, y - s * .95, s * .3, s * .95, "#f8edd3"), rect(x + s * .07, y - s * .95, s * .07, s * .95, "#000", opacity=".1"),
         poly([(x - s * .2, y - s * .95), (x - s * .01, y - s * 1.75), (x + s * .18, y - s * .95)], "#3f5868"), rect(x - s * .018, y - s * 1.88, s * .018, s * .16, "#e2b765")]
    for i in range(4):
        cx = x + s * (.26 + .17 * i)
        o.append(tag("path", d=f"M{f(cx)} {f(y - s * .12)}v{f(-s * .16)}a{f(s * .04)} {f(s * .05)} 0 01{f(s * .08)} 0v{f(s * .16)}z", fill="#ffdf8c"))
    o.append(tag("path", d=f"M{f(x - s * .07)} {f(y)}v{f(-s * .22)}a{f(s * .06)} {f(s * .07)} 0 01{f(s * .12)} 0v{f(s * .22)}z", fill="#7a2e1f"))
    o.append(circle(x - s * .01, y - s * .7, s * .06, "#ffdf8c", stroke="#c9a86a", stroke_width=2))
    return "".join(o)


def fence(x0, x1, y):
    o = [rect(x0, y - 18, x1 - x0, 3, "#f6ecd6"), rect(x0, y - 8, x1 - x0, 3, "#f6ecd6")]
    o += [poly([(x, y), (x, y - 21), (x + 3, y - 25), (x + 6, y - 21), (x + 6, y)], "#fff7e6") for x in range(int(x0), int(x1), 12)]
    return "".join(o)


def lamp(x, y, h):
    return rect(x - 2, y - h, 4, h, "#1d2a26") + circle(x, y - h - 6, 30, "url(#sun)") + poly([(x - 7, y - h - 14), (x + 7, y - h - 14), (x + 5, y - h), (x - 5, y - h)], "#ffe9ae") + poly([(x - 9, y - h - 14), (x, y - h - 22), (x + 9, y - h - 14)], "#1d2a26")


def leaves(r, n, y0, y1, x0=0, x1=W):
    return "".join(tag("ellipse", cx=f(r.uniform(x0, x1)), cy=f(r.uniform(y0, y1)), rx=f(r.uniform(2, 4.5)), ry=f(r.uniform(1.2, 2.4)), fill=r.choice(["#e5803a", "#f0b840", "#c4502a", "#d9634a"])) for _ in range(n))


def sky(r, sun=(840, 330)):
    return rect(0, 0, W, H, "url(#sky)") + circle(*sun, 210, "url(#sun)") + cloud(r, 250, 130, 78) + cloud(r, 620, 80, 62) + cloud(r, 1010, 140, 88) + hills(352, "#7d93a0", 190, 26) + hills(380, "#5d7a6c", 130, 16)


def town():
    r = random.Random(11)
    o = [sky(r), rect(0, 412, W, H - 412, "url(#grass)")]
    o += [tree(r, x, 420, s, LEAF[k]) for x, s, k in ((60, 170, 3), (330, 150, 1), (505, 165, 0), (640, 130, 1), (905, 175, 2), (1150, 190, 0))]
    o += [church(690, 424, 118), house(110, 430, 170, 150, "#6f9aa0", "#3c4a52", 2, 3), house(385, 430, 112, 104, "#d8a14a", "#6b3226", 1, 2, True), house(945, 430, 178, 160, "#c9604a", "#3a3f48", 2, 3), house(560, 428, 96, 88, "#e9d8b0", "#58412f", 1, 2, True)]
    o += [poly([(0, 560), (0, 500), (600, 440), (W, 492), (W, 560)], "#8b7a68"), poly([(0, 560), (0, 516), (600, 449), (W, 506), (W, 560)], "#6d5f55"), fence(20, 330, 452), fence(900, 1200, 454)]
    o += [lamp(540, 462, 92), lamp(860, 466, 96), tree(r, 30, 500, 210, LEAF[2]), leaves(r, 130, 440, 556)]
    return o


def harvest():
    r = random.Random(23)
    o = [sky(r, (560, 340)), rect(0, 396, W, H - 396, "url(#field)")]
    o += [tag("path", d=f"M600 392L{x} 560", stroke="#6f4514", stroke_width=2.2, opacity=".55") for x in range(-900, 2200, 120)]
    o += [tree(r, x, 404, s, LEAF[k]) for x, s, k in ((40, 160, 1), (170, 140, 0), (300, 120, 3), (1000, 170, 2), (1140, 190, 1))]
    x, y = 720, 428                                                       # the barn: a broken roof, a cross-braced door, a silo beside it
    o += [rect(x + 214, y - 190, 46, 190, "#c9ccc4"), rect(x + 244, y - 190, 16, 190, "#000", opacity=".16"), tag("path", d=f"M{x + 214} {y - 190}a23 25 0 0146 0z", fill="#7f929b"),
          rect(x, y - 104, 200, 104, "#a63a2a"), poly([(x - 10, y - 100), (x + 22, y - 152), (x + 100, y - 186), (x + 178, y - 152), (x + 210, y - 100)], "#4a3a3c"), poly([(x + 6, y - 104), (x + 32, y - 146), (x + 100, y - 174), (x + 168, y - 146), (x + 194, y - 104)], "#b84431")]
    o += [rect(x + i * 14, y - 104, 1.4, 104, "#000", opacity=".14") for i in range(1, 14)]
    o += [rect(x + 66, y - 70, 68, 70, "#fff4dc"), rect(x + 71, y - 65, 58, 65, "#8f2f22"), tag("path", d=f"M{x + 71} {y - 65}l58 65M{x + 129} {y - 65}l-58 65", stroke="#fff4dc", stroke_width=5), window(x + 88, y - 146, 24, 24)]
    for bx, by, s in ((420, 446, 26), (520, 420, 16), (300, 474, 36), (1040, 470, 32), (610, 486, 40)):          # straw bales
        o += [tag("ellipse", cx=bx, cy=by + s * .8, rx=f(s * 1.3), ry=f(s * .2), fill="#000", opacity=".2"), rect(bx - s * .2, by - s, s * 1.1, s * 1.85, "#b98224", rx=f(s * .4)), circle(bx - s * .2, by - s * .08, s * .92, "#e3b04b")]
        o += [circle(bx - s * .2, by - s * .08, s * k, "none", stroke="#a8751f", stroke_width=1.6) for k in (.7, .46, .22)]
    for px in range(60, 1180, 74):                                          # pumpkins along the front
        s, py = r.uniform(11, 19), r.uniform(520, 546)
        o += [tag("ellipse", cx=f(px + k * s * .55), cy=f(py), rx=f(s * .62), ry=f(s * .8), fill=c) for k, c in ((-1, "#c85a17"), (1, "#c85a17"), (0, "#ee8428"))] + [rect(px - 1.6, py - s * 1.15, 3.4, s * .45, "#4c5a26")]
    return o + [leaves(r, 60, 430, 556)]


def lake():
    r = random.Random(37)
    o = [sky(r, (520, 350)), rect(0, 398, W, 60, "#5b7038")]
    o += [tree(r, x, 414, s, LEAF[k]) for x, s, k in ((70, 170, 0), (200, 140, 1), (420, 130, 3), (560, 120, 0), (870, 150, 1), (1010, 170, 2), (1150, 180, 0))]
    o += [house(260, 418, 104, 74, "#efe2c4", "#6b3226", 1, 2, True), church(690, 418, 92), house(905, 418, 92, 66, "#8fb0a8", "#3c4a52", 1, 2, True), rect(0, 418, W, H - 418, "url(#lake)")]
    for i in range(150):
        y = 424 + (i / 150) ** 1.5 * 130
        o.append(rect(r.uniform(0, W), y, r.uniform(20, 90) * (.5 + i / 150), r.uniform(1, 2.4), r.choice(["#ffe2a6", "#e9b877", "#9cc0c4", "#17384a"]), opacity=".45"))
    for bx, by, s, sail in ((470, 470, 50, "#fff4dc"), (820, 505, 84, "#f6d9a0"), (1070, 462, 38, "#fff4dc")):
        o += [tag("path", d=f"M{bx - s * .7} {by}h{f(s * 1.4)}q{f(-s * .16)} {f(s * .24)} {f(-s * .4)} {f(s * .24)}h{f(-s * .66)}q{f(-s * .24)} 0 {f(-s * .34)} {f(-s * .24)}z", fill="#7a2e1f"),
              rect(bx - 1.5, by - s * 1.6, 3, s * 1.6, "#3a2418"), poly([(bx + 4, by - s * 1.55), (bx + s * .66, by - s * .12), (bx + 4, by - s * .12)], sail), poly([(bx - 4, by - s * 1.3), (bx - s * .5, by - s * .12), (bx - 4, by - s * .12)], "#e5803a"),
              rect(bx - s * .5, by + s * .3, s, 2, sail, opacity=".5"), rect(bx - s * .3, by + s * .42, s * .6, 2, sail, opacity=".35")]
    return o + [tag("path", d="M0 560V520q160-40 330 40zM1200 560V512q-140-20-260 48z", fill="#2f4a24"), leaves(r, 50, 526, 556, 0, 250), leaves(r, 40, 526, 556, 1010, W)]


def engraving():
    """a hall of columns with an open arch, a rising sun and water, in lines only"""
    p = []
    line = lambda x1, y1, x2, y2: p.append(f"M{f(x1)} {f(y1)}L{f(x2)} {f(y2)}")
    cx, hor = 450, 560
    for i in range(61):                                                     # the rays, broken so that the light seems to grow
        a = math.pi * i / 60
        for r0, r1 in ((96, 150 + 34 * (i % 2)), (200 + 26 * (i % 3), 330)):
            line(cx + math.cos(a) * r0, hor - math.sin(a) * r0, cx + math.cos(a) * min(r1, 330), hor - math.sin(a) * min(r1, 330))
    p += [f"M{cx - k} {hor}a{k} {k} 0 01{2 * k} 0" for k in (60, 68, 76, 330, 340, 356)]
    for i in range(1, 11):                                                   # voussoirs of the arch
        a = math.pi * i / 11
        line(cx + math.cos(a) * 340, hor - math.sin(a) * 340, cx + math.cos(a) * 356, hor - math.sin(a) * 356)
    for i in range(18):                                                      # water
        y = hor + 6 + i * i * .62
        for k in range(-3, 4):
            w = 26 + i * 4.5
            x = cx + k * (w * 2.1) + (w if i % 2 else 0)
            if abs(x - cx) + w / 2 < 326:
                line(x - w / 2, y, x + w / 2, y)
    for x0 in (cx - 352, cx + 352):                                          # two columns: fluting closer at the edge, for the shade
        for k in (-34, -31, -27, -22, -16, -8, 2, 13, 22, 28, 32, 34):
            line(x0 + k * .93, 250, x0 + k, 770)
        for y, w in ((244, 40), (236, 44), (224, 50), (218, 50), (770, 38), (780, 44), (792, 52), (806, 52)):
            line(x0 - w, y, x0 + w, y)
        p += [f"M{f(x0 + s * 44)} 236q{f(s * 20)} -6 {f(s * 14)} 10q{f(-s * 4)} 10 {f(-s * 13)} 4" for s in (-1, 1)]
    for y in (150, 156, 196, 202, 214):                                      # the beam, its triglyphs and the gable
        line(cx - 420, y, cx + 420, y)
    for i in range(22):
        x = cx - 410 + i * 39
        p += [f"M{f(x + k)} 160V192" for k in (0, 5, 10)]
    p += [f"M{cx - 420} 146L{cx} 40L{cx + 420} 146M{cx - 376} 146L{cx} 52L{cx + 376} 146"]
    for i in range(1, 24):                                                   # hatching of the gable
        x = cx - 340 + i * 28.5
        top = 52 + abs(x - cx) * .25
        line(x, 146, x + (146 - top) * .28, top + (146 - top) * .28)
    p += [f"M{cx - k} 120a{k} {k} 0 10{2 * k} 0a{k} {k} 0 10{-2 * k} 0" for k in (14, 19)]
    for y in (812, 824, 838, 854):                                           # steps
        line(cx - 410 - (y - 812) * .9, y, cx + 410 + (y - 812) * .9, y)
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 900 900" fill="none" stroke="#e2b765" stroke-width="1.3" opacity=".8"><path d="{"".join(p)}"/></svg>\n')


def main():
    out = Path(sys.argv[1])
    for name, fn in (("town", town), ("harvest", harvest), ("lake", lake)):
        (out / f"{name}.svg").write_text(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}">{DEFS}{"".join(fn())}</svg>\n')
    (out / "engraving.svg").write_text(engraving())


if __name__ == "__main__":
    main()
