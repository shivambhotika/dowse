#!/usr/bin/env python3
"""Draws every in-app picture once and saves it as SVG (Mac, iPhone) and as Android vector files.

Usage: python3 scripts/make-art.py [repo folder]
The canvas is 240 x 180. The gold line always starts at the left edge and ends in a dot
on the thing that was found, like the app icon.
"""
import json, math, os, sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else "."
W, H = 240, 180
K = 0.5523
THEMES = {
    "light": dict(paper="#FFFFFF", paper2="#F1F1F4", edge="#CFCFD6", ink="#D3D3DA", ink2="#A9A9B3", body="#E4E4E9", screen="#FBFBFC",
                  folder="#9DB8EC", folder2="#C3D4F5", gold="#E5B84B", ore=("#E8892A", "#F0A93F", "#E5B84B"), dot="#E5B84B", on="#1A1408"),
    "dark": dict(paper="#34343B", paper2="#26262B", edge="#4B4B54", ink="#55555F", ink2="#7C7C88", body="#2B2B31", screen="#17171B",
                 folder="#3E5A93", folder2="#5474B5", gold="#E5B84B", ore=("#E8892A", "#F5B84A", "#FFE2A6"), dot="#FFE2A6", on="#1A1408"),
}


class Path:
    def __init__(self): self.c = []
    def M(self, x, y): self.c.append(("M", [(x, y)])); return self
    def L(self, x, y): self.c.append(("L", [(x, y)])); return self
    def C(self, *p): self.c.append(("C", [(p[0], p[1]), (p[2], p[3]), (p[4], p[5])])); return self
    def Z(self): self.c.append(("Z", [])); return self
    def move(self, dx=0, dy=0, deg=0, about=(0, 0)):
        a = math.radians(deg); ox, oy = about; out = Path()
        for op, pts in self.c:
            out.c.append((op, [(ox + (x - ox) * math.cos(a) - (y - oy) * math.sin(a) + dx,
                                oy + (x - ox) * math.sin(a) + (y - oy) * math.cos(a) + dy) for x, y in pts]))
        return out
    def d(self): return "".join(op + " ".join(f"{x:.2f},{y:.2f}" for x, y in pts) for op, pts in self.c)
    def points(self, n=24):
        out, cur = [], None
        for op, pts in self.c:
            if op == "C":
                for i in range(1, n + 1):
                    t = i / n; u = 1 - t; p = [cur] + pts
                    out.append(tuple(u**3 * p[0][k] + 3*u*u*t * p[1][k] + 3*u*t*t * p[2][k] + t**3 * p[3][k] for k in (0, 1)))
                cur = pts[-1]
            elif pts: cur = pts[0]; out.append(cur)
            else: out.append(out[0])
        return out


def rrect(x, y, w, h, r):
    k = r * (1 - K); X, Y = x + w, y + h
    return (Path().M(x + r, y).L(X - r, y).C(X - k, y, X, y + k, X, y + r).L(X, Y - r).C(X, Y - k, X - k, Y, X - r, Y)
            .L(x + r, Y).C(x + k, Y, x, Y - k, x, Y - r).L(x, y + r).C(x, y + k, x + k, y, x + r, y).Z())
def circle(cx, cy, r): return rrect(cx - r, cy - r, 2 * r, 2 * r, r)
def line(*p):
    q = Path().M(*p[0])
    for a in p[1:]: q.L(*a)
    return q
def dashed(path, on=6, off=5):
    """Dashes are drawn as separate short lines, because Android vectors have no dash setting."""
    pts, out, left, draw = path.points(), Path(), on, True
    out.M(*pts[0])
    for a, b in zip(pts, pts[1:]):
        seg = math.dist(a, b); pos = 0
        while seg - pos > left:
            pos += left; p = (a[0] + (b[0] - a[0]) * pos / seg, a[1] + (b[1] - a[1]) * pos / seg)
            out.L(*p) if draw else out.M(*p)
            draw = not draw; left = on if draw else off
        left -= seg - pos
        if draw: out.L(*b)
    return out


class Art:
    def __init__(self, theme): self.t = THEMES[theme]; self.items = []
    def fill(self, p, color, alpha=1.0): self.items.append((p, color, None, 0, alpha)); return self
    def stroke(self, p, color, w=1.5, alpha=1.0): self.items.append((p, None, color, w, alpha)); return self
    def paper(self, x, y, w=62, h=80, deg=0, lines=5, head=None, mark=None):
        t, c = self.t, (x + w / 2, y + h / 2)
        r = lambda p: p.move(deg=deg, about=c)
        self.fill(r(rrect(x, y, w, h, 7)), t["paper"]).stroke(r(rrect(x, y, w, h, 7)), t["edge"], 1.25)
        self.fill(r(rrect(x + 9, y + 10, w * 0.42, 5, 2.5)), head or t["ink2"])
        for i in range(lines):
            ww = (w - 18) * [1, 0.86, 0.95, 0.7, 0.9, 0.6][i % 6]; yy = y + 24 + i * 9.5
            if mark == i: self.fill(r(rrect(x + 6, yy - 3.5, ww + 6, 10.5, 3)), t["gold"], 0.95); self.fill(r(rrect(x + 9, yy, ww, 3.5, 1.75)), t["on"], 0.7)
            else: self.fill(r(rrect(x + 9, yy, ww, 3.5, 1.75)), t["ink"])
        return self
    def ghost(self, x, y, w=62, h=80, deg=0):
        p = rrect(x, y, w, h, 7).move(deg=deg, about=(x + w / 2, y + h / 2))
        return self.stroke(dashed(p), self.t["ink2"], 1.75)
    def ore(self, p, w=7): return self.stroke(p, "ore", w)
    def dot(self, x, y, r=8, hollow=False):
        if hollow: return self.fill(circle(x, y, r), self.t["paper2"]).stroke(circle(x, y, r - 1.5), self.t["dot"], 3)
        return self.fill(circle(x, y, r), self.t["dot"])
    def tick(self, x, y, r=13):
        return self.fill(circle(x, y, r), self.t["gold"]).stroke(line((x - r*.42, y + r*.04), (x - r*.1, y + r*.36), (x + r*.46, y - r*.34)), self.t["on"], 3)
    def laptop(self, x, y, w=104, h=68, dim=False):
        t = self.t
        self.fill(rrect(x, y, w, h, 7), t["body"]).stroke(rrect(x, y, w, h, 7), t["edge"], 1.25)
        self.fill(rrect(x + 5, y + 5, w - 10, h - 10, 3.5), t["paper2"] if dim else t["screen"])
        return self.fill(rrect(x - 12, y + h, w + 24, 8, 4), t["edge"])
    def phone(self, x, y, w=42, h=80):
        t = self.t
        return self.fill(rrect(x, y, w, h, 9), t["body"]).stroke(rrect(x, y, w, h, 9), t["edge"], 1.25).fill(rrect(x + 4, y + 4, w - 8, h - 8, 6), t["screen"]).fill(rrect(x + w/2 - 7, y + 8, 14, 3.5, 1.75), t["ink2"])
    def folder_back(self, x, y, w=112, h=76):
        c, tab, tw = 11, 10, w * 0.4; X, Y = x + w, y + h; k = c * (1 - K)
        p = (Path().M(x, y + c).C(x, y + k, x + k, y, x + c, y).L(x + tw - 7, y).C(x + tw + 2, y, x + tw + 2, y + tab, x + tw + 10, y + tab)
             .L(X - c, y + tab).C(X - k, y + tab, X, y + tab + k, X, y + tab + c).L(X, Y - c).C(X, Y - k, X - k, Y, X - c, Y).L(x + c, Y).C(x + k, Y, x, Y - k, x, Y - c).Z())
        return self.fill(p, self.t["folder"])
    def folder_front(self, x, y, w=112, h=54):
        return self.fill(rrect(x, y, w, h, 12), self.t["folder2"], 0.93).stroke(rrect(x + .6, y + .6, w - 1.2, h - 1.2, 11.5), "#FFFFFF", 1.2, 0.35)


def welcome(a):
    a.folder_back(76, 62); a.paper(84, 34, 54, 72, -8, 3); a.paper(126, 34, 54, 72, 9, 3); a.paper(104, 24, 58, 78, 1, 4); a.folder_front(76, 88)
    a.ore(Path().M(0, 158).C(34, 156, 44, 128, 70, 122).C(100, 114, 118, 124, 136, 106).C(150, 92, 152, 78, 160, 62)).dot(161, 60, 9)
def connect_phone(a):
    a.laptop(38, 48); a.phone(174, 60)
    for i in range(3): a.fill(rrect(50, 62 + i * 12, [52, 40, 46][i], 5, 2.5), a.t["ink"])
    a.ore(Path().M(0, 146).C(40, 150, 70, 112, 104, 100).C(136, 90, 140, 132, 166, 122).C(180, 116, 184, 108, 194, 100)).dot(195, 99, 9)
def nothing_found(a):
    a.paper(38, 62, 54, 70, -6, 4).paper(158, 58, 54, 70, 7, 4); a.ghost(94, 44, 62, 80, 1)
    a.ore(Path().M(0, 162).C(40, 160, 58, 142, 92, 140).C(122, 138, 134, 154, 160, 150).C(178, 147, 188, 140, 200, 136)).dot(202, 135, 9, True)
def nothing_due(a):
    t = a.t
    a.fill(rrect(62, 34, 116, 108, 13), t["paper"]).stroke(rrect(62, 34, 116, 108, 13), t["edge"], 1.25)
    a.fill(rrect(62, 34, 116, 27, 13), t["body"]).fill(Path().M(62, 48).L(178, 48).L(178, 62).L(62, 62).Z(), t["body"])
    for x in (90, 150): a.fill(rrect(x - 3, 26, 6, 17, 3), t["ink2"])
    for r in range(3):
        for c in range(5): a.fill(circle(80 + c * 20, 80 + r * 21, 4), t["ink"])
    a.ore(Path().M(0, 122).C(36, 122, 44, 101, 80, 101).L(140, 101)).dot(140, 101, 9)
def all_sorted(a):
    a.folder_back(28, 66, 84, 60).folder_front(28, 88, 84, 42); a.folder_back(130, 66, 84, 60).paper(146, 44, 44, 56, 5, 2); a.folder_front(130, 88, 84, 42)
    a.ore(Path().M(0, 160).C(30, 160, 40, 148, 70, 146).C(110, 143, 128, 152, 150, 138).C(162, 130, 166, 122, 172, 112)); a.tick(173, 109, 14)
def nothing_to_clean(a):
    t = a.t
    a.fill(Path().M(88, 58).L(152, 58).L(146, 134).C(145.6, 139, 142, 142, 137, 142).L(103, 142).C(98, 142, 94.4, 139, 94, 134).Z(), t["paper"]).stroke(Path().M(88, 58).L(152, 58).L(146, 134).C(145.6, 139, 142, 142, 137, 142).L(103, 142).C(98, 142, 94.4, 139, 94, 134).Z(), t["edge"], 1.5)
    a.fill(rrect(80, 46, 80, 12, 6), t["body"]).stroke(rrect(80, 46, 80, 12, 6), t["edge"], 1.25).stroke(Path().M(108, 46).C(108, 34, 132, 34, 132, 46), t["edge"], 4)
    for x in (108, 120, 132): a.stroke(line((x, 74), (x + (120 - x) * .12, 124)), t["ink"], 4)
    a.ore(Path().M(0, 160).C(50, 164, 90, 158, 128, 156).C(166, 154, 176, 138, 190, 112)); a.tick(191, 108, 14)
def vault_locked(a):
    t = a.t
    a.fill(rrect(58, 62, 124, 78, 14), "#3B4A63").fill(rrect(64, 52, 112, 24, 11), "#2F5A4A").fill(rrect(58, 64, 124, 80, 14), "#3B4A63").stroke(rrect(58.6, 64.6, 122.8, 78.8, 13.5), "#FFFFFF", 1.2, 0.2)
    a.fill(rrect(72, 78, 46, 5.5, 2.75), "#FFFFFF", .85).fill(rrect(72, 90, 30, 4, 2), "#FFFFFF", .45)
    a.ore(Path().M(0, 160).C(34, 160, 56, 152, 82, 134).C(98, 123, 108, 118, 122, 116))
    a.stroke(Path().M(125, 106).L(125, 98).C(125, 84, 147, 84, 147, 98).L(147, 106), t["gold"], 5).fill(rrect(118, 104, 36, 28, 7), t["gold"]).fill(circle(136, 116, 3.6), t["on"]).fill(rrect(134.6, 116, 2.8, 9, 1.4), t["on"])
def vault_empty(a):
    t = a.t
    a.stroke(dashed(rrect(64, 40, 112, 60, 12)), t["ink2"], 1.75).stroke(dashed(rrect(58, 56, 124, 60, 12)), t["ink2"], 1.75)
    a.fill(rrect(52, 74, 136, 72, 14), t["paper"]).stroke(rrect(52, 74, 136, 72, 14), t["edge"], 1.25).fill(rrect(66, 88, 48, 5.5, 2.75), t["ink2"]).fill(rrect(66, 100, 32, 4, 2), t["ink"])
    a.ore(Path().M(0, 164).C(40, 164, 70, 156, 100, 138).C(124, 124, 138, 128, 156, 116)); a.fill(circle(160, 113, 13), t["gold"]).stroke(line((160, 106.5), (160, 119.5)), t["on"], 3).stroke(line((153.5, 113), (166.5, 113)), t["on"], 3)
def mac_asleep(a):
    a.laptop(104, 50, dim=True); a.stroke(line((146, 74), (164, 74), (146, 92), (164, 92)), a.t["ink2"], 4)
    a.ore(Path().M(0, 146).C(24, 146, 38, 126, 58, 116)); a.dot(61, 114, 8, True)
    a.stroke(dashed(Path().M(74, 107).C(82, 102, 88, 98, 98, 94), 5, 6), a.t["ink2"], 4)
def empty_folder(a):
    a.folder_back(64, 58); a.ghost(92, 32, 54, 72, 3); a.folder_front(64, 84)
    a.ore(Path().M(0, 162).C(40, 160, 56, 146, 84, 146).C(112, 146, 132, 156, 158, 142).C(174, 133, 180, 124, 190, 112)); a.fill(circle(192, 109, 13), a.t["gold"]).stroke(line((192, 102.5), (192, 115.5)), a.t["on"], 3).stroke(line((185.5, 109), (198.5, 109)), a.t["on"], 3)
def ask(a):
    a.paper(134, 30, 80, 112, 3, 7, mark=3)
    a.fill(Path().M(38, 46).L(98, 46).C(106, 46, 110, 50, 110, 58).L(110, 78).C(110, 86, 106, 90, 98, 90).L(62, 90).L(48, 101).L(50, 90).L(38, 90).C(30, 90, 26, 86, 26, 78).L(26, 58).C(26, 50, 30, 46, 38, 46).Z(), a.t["body"]).stroke(Path().M(38, 46).L(98, 46).C(106, 46, 110, 50, 110, 58).L(110, 78).C(110, 86, 106, 90, 98, 90).L(62, 90).L(48, 101).L(50, 90).L(38, 90).C(30, 90, 26, 86, 26, 78).L(26, 58).C(26, 50, 30, 46, 38, 46).Z(), a.t["edge"], 1.25)
    a.fill(rrect(40, 60, 54, 5, 2.5), a.t["ink2"]).fill(rrect(40, 72, 34, 5, 2.5), a.t["ink2"])
    a.ore(Path().M(0, 154).C(36, 154, 56, 134, 80, 124).C(102, 115, 114, 114, 134, 90)).dot(136, 87, 9)
def share_sent(a):
    a.phone(30, 58); a.fill(rrect(38, 82, 26, 34, 4), a.t["paper"]).stroke(dashed(rrect(38, 82, 26, 34, 4), 4, 4), a.t["ink2"], 1.4)
    a.laptop(114, 44, 98, 66); a.paper(148, 52, 32, 42, 2, 2)
    a.ore(Path().M(52, 100).C(76, 100, 78, 134, 104, 134).C(134, 134, 140, 108, 158, 92)); a.tick(161, 87, 13)
def history(a):
    a.paper(134, 36, 62, 82, 4, 5); a.ghost(46, 52, 62, 82, -4)
    a.ore(Path().M(150, 146).C(126, 166, 84, 164, 76, 140).C(74, 132, 76, 124, 78, 114), 6)
    a.ore(line((66, 124), (78, 110), (92, 122)), 6)

ALL = dict(Welcome=welcome, ConnectPhone=connect_phone, NothingFound=nothing_found, NothingDue=nothing_due, AllSorted=all_sorted,
           NothingToClean=nothing_to_clean, VaultLocked=vault_locked, VaultEmpty=vault_empty, MacAsleep=mac_asleep, EmptyFolder=empty_folder,
           Ask=ask, ShareSent=share_sent, History=history)


def svg(art):
    o = art.t["ore"]
    s = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">',
         f'<defs><linearGradient id="ore" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="200" y2="0"><stop offset="0" stop-color="{o[0]}"/><stop offset="0.55" stop-color="{o[1]}"/><stop offset="1" stop-color="{o[2]}"/></linearGradient></defs>']
    for p, f, st, w, al in art.items:
        if f: s.append(f'<path d="{p.d()}" fill="{f}"' + (f' fill-opacity="{al}"' if al < 1 else "") + "/>")
        else: s.append(f'<path d="{p.d()}" fill="none" stroke="{"url(#ore)" if st == "ore" else st}" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round"' + (f' stroke-opacity="{al}"' if al < 1 else "") + "/>")
    return "\n".join(s + ["</svg>", ""])


def android(art):
    o = art.t["ore"]; f8 = lambda c: "#FF" + c[1:]
    s = ['<?xml version="1.0" encoding="utf-8"?>', '<!-- Made by scripts/make-art.py. Change the script, not this file. -->',
         '<vector xmlns:android="http://schemas.android.com/apk/res/android" xmlns:aapt="http://schemas.android.com/aapt"',
         f'    android:width="{W}dp" android:height="{H}dp" android:viewportWidth="{W}" android:viewportHeight="{H}">']
    for p, f, st, w, al in art.items:
        if f: s.append(f'  <path android:pathData="{p.d()}" android:fillColor="{f8(f)}" android:fillAlpha="{al}"/>')
        else:
            base = f'  <path android:pathData="{p.d()}" android:strokeWidth="{w}" android:strokeLineCap="round" android:strokeLineJoin="round" android:strokeAlpha="{al}"'
            if st == "ore":
                s.append(base + '>\n    <aapt:attr name="android:strokeColor"><gradient android:type="linear" android:startX="0" android:startY="0" android:endX="200" android:endY="0">'
                         f'<item android:offset="0" android:color="{f8(o[0])}"/><item android:offset="0.55" android:color="{f8(o[1])}"/><item android:offset="1" android:color="{f8(o[2])}"/></gradient></aapt:attr>\n  </path>')
            else: s.append(base + f' android:strokeColor="{f8(st)}"/>')
    return "\n".join(s + ["</vector>", ""])


def save(path, text):
    path = os.path.join(ROOT, path); os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f: f.write(text)

for name, draw in ALL.items():
    pics = {}
    for theme in THEMES: pics[theme] = Art(theme); draw(pics[theme])
    snake = "art_" + "".join("_" + c.lower() if c.isupper() else c for c in name).lstrip("_")
    for catalog in ("Xcode/Assets.xcassets", "Companion/iOS/Assets.xcassets"):
        folder = f"{catalog}/Art{name}.imageset"
        for theme in THEMES: save(f"{folder}/{theme}.svg", svg(pics[theme]))
        save(f"{folder}/Contents.json", json.dumps({"images": [
            {"filename": "light.svg", "idiom": "universal"},
            {"appearances": [{"appearance": "luminosity", "value": "dark"}], "filename": "dark.svg", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1}, "properties": {"preserves-vector-representation": True}}, indent=2) + "\n")
    save(f"Companion/Android/app/src/main/res/drawable/{snake}.xml", android(pics["light"]))
    save(f"Companion/Android/app/src/main/res/drawable-night/{snake}.xml", android(pics["dark"]))
print(f"Saved {len(ALL)} pictures, each in light and dark, for Mac, iPhone and Android.")
