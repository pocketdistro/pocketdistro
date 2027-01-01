"""The App Store pictures of iPhone Duo's large display: a half-open device in perspective, a headline beside it.

Usage: python -X utf8 scripts/compose-duo.py <raw> <out> [language]
Raw pictures: showcase.yml, artifact showcase-duo (2007x2853 upright, 2853x2007 on its side). Output 2853x2007.
"""
import math
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

BOLD, SEMI = 'C:/Windows/Fonts/segoeuib.ttf', 'C:/Windows/Fonts/segoeui.ttf'
W, H, Q = 2853, 2007, 2                                     # (drawn twice as large, then made smaller: clean edges)
PRO = {'en': 'Pocket Distro Pro', 'tr': 'Pocket Distro Pro'}
# raw, pose, {language: (headline, subline)}, glow
FRAMES = [
    ('laptop-sheet', 'laptop', {'en': ('A tiny\nLinux laptop', 'Your program on top,\na trackpad below'), 'tr': ('Cebinde\nminik laptop', 'Programın üstte,\ntrackpad altta')}, (52, 211, 153)),
    ('book-game', 'book', {'en': ('Write a game.\nPlay it.', 'Two windows,\nnothing across the fold'), 'tr': ('Oyunu yaz.\nSonra oyna.', 'Yan yana\niki pencere')}, (96, 165, 250)),
    ('laptop-notes', 'laptop-left', {'en': ('Half open,\nhands on', 'Tap to click,\ntwo fingers to scroll'), 'tr': ('Yarı aç,\nyazmaya başla', 'Dokun ve tıkla,\niki parmakla kaydır')}, (167, 139, 250)),
    ('book-notes', 'book', {'en': ('Open it\nlike a book', 'The budget on one side,\nnotes on the other'), 'tr': ('Kitap gibi\naç', 'Bir yanda bütçe,\nbir yanda notlar')}, (52, 211, 153)),
    ('flat', 'flat', {'en': ('Unfold a whole desktop', 'Real Linux programs in windows'), 'tr': ('Açınca koca bir masaüstü', 'Gerçek Linux programları pencerelerde')}, (96, 165, 250)),
]


def backdrop(glow, at):
    y = np.linspace(0, 1, H)[:, None, None]
    img = np.broadcast_to(np.array([40, 38, 112]) * (1 - y) + np.array([14, 14, 48]) * y, (H, W, 3)).copy()
    yy, xx = np.mgrid[0:H, 0:W]
    for (cx, cy), r, c, a in ((at, 1500, glow, 0.62), ((W * 0.02, H * 0.0), 1700, (96, 84, 246), 0.50)):
        d = np.clip(1 - np.hypot(xx - cx, yy - cy) / r, 0, 1) ** 2
        img += d[..., None] * np.array(c) * a
    img += np.random.default_rng(7).uniform(-1.2, 1.2, (H, W, 1))  # (no bands)
    return Image.fromarray(np.clip(img, 0, 255).astype('uint8')).resize((W * Q, H * Q), Image.BICUBIC).convert('RGBA')


def coeffs(src, dst):
    a, b = [], []
    for (x, y), (u, v) in zip(dst, src):
        a += [[x, y, 1, 0, 0, 0, -u * x, -u * y], [0, 0, 0, x, y, 1, -v * x, -v * y]]
        b += [u, v]
    return np.linalg.solve(np.array(a, float), np.array(b, float)).tolist()


def warp(img, quad):
    w, h = img.size
    return img.transform((W * Q, H * Q), Image.PERSPECTIVE, coeffs([(0, 0), (w, 0), (w, h), (0, h)], quad), Image.BICUBIC)


def corners(size, r, which):
    """A mask with the named corners round (tl tr br bl)."""
    m = Image.new('L', size, 255)
    w, h = size
    c = Image.new('L', (r, r), 0)
    ImageDraw.Draw(c).ellipse((0, 0, 2 * r, 2 * r), fill=255)
    for n, pos, turn in (('tl', (0, 0), 0), ('tr', (w - r, 0), 270), ('br', (w - r, h - r), 180), ('bl', (0, h - r), 90)):
        if n in which:
            m.paste(c.rotate(turn), pos)
    return m


def half(img, which, r, bez, body):
    """One half of the display in its rim; the fold's side has none."""
    w, h = img.size
    sides = {('tl', 'tr'): (bez, bez, bez, 0), ('br', 'bl'): (bez, 0, bez, bez), ('tl', 'bl'): (bez, bez, 0, bez), ('tr', 'br'): (0, bez, bez, bez)}[which]
    l, t, rr, b = sides
    out = Image.new('RGBA', (w + l + rr, h + t + b), body + (255,))
    out.putalpha(corners(out.size, r + bez, which))
    inner = Image.new('RGBA', (w + l + rr - 12, h + t + b - 12), (9, 10, 14, 255))       # (the metal edge, then the black rim)
    rim = Image.new('RGBA', out.size)
    rim.paste(inner, (6 if l else 0, 6 if t else 0), corners(inner.size, r + bez - 6, which))
    out.alpha_composite(rim)
    scr = img.convert('RGBA')
    scr.putalpha(corners(img.size, r, which))
    out.alpha_composite(scr, (l, t))
    return out, sides


def shade(img, a, b, across):
    """Light falls off towards the fold: the alpha of black from a to b."""
    w, h = img.size
    g = np.linspace(a, b, h if across else w)
    g = np.broadcast_to(g[:, None] if across else g[None, :], (h, w))
    s = Image.new('RGBA', img.size, (0, 0, 0, 255))
    s.putalpha(ImageChops.multiply(Image.fromarray((g * 255).astype('uint8')), img.getchannel('A')))
    out = img.copy()
    out.alpha_composite(s)
    return out


def view(eye, target):
    eye, target = np.array(eye, float), np.array(target, float)
    f = target - eye
    f /= np.linalg.norm(f)
    r = np.cross(f, (0, 1, 0))
    r /= np.linalg.norm(r)
    return eye, r, np.cross(r, f), f


def halfopen(canvas, raw, pose):
    w, h = raw.size
    unit = 1 / max(w, h)
    r, bez, body = 92, 34, (122, 126, 140)
    if pose.startswith('laptop'):
        a, b = half(raw.crop((0, 0, w, h // 2)), ('tl', 'tr'), r, bez, body), half(raw.crop((0, h // 2, w, h)), ('br', 'bl'), r, bez, body)
        t = math.radians(112)
        up, x = np.array([0, math.sin(t), math.cos(t)]), np.array([1, 0, 0])
        ww, h1, h2 = a[0].width * unit, a[0].height * unit, b[0].height * unit
        o = -x * ww / 2
        quads = [(shade(a[0], 0, 0.10, True), [o + up * h1, o + x * ww + up * h1, o + x * ww, o]),
                 (shade(b[0], 0.16, 0, True), [o, o + x * ww, o + x * ww + [0, 0, h2], o + [0, 0, h2]])]
        side = -1 if pose.endswith('left') else 1
        eye, target = (0.46 * side, 1.02, 2.0), (0, 0.14, 0.08)
        ground = [quads[1][1][i] for i in range(4)]
        thick = np.array([0, -0.012, 0])
    else:
        a, b = half(raw.crop((0, 0, w // 2, h)), ('tl', 'bl'), r, bez, body), half(raw.crop((w // 2, 0, w, h)), ('tr', 'br'), r, bez, body)
        t = math.radians(136) / 2
        dl, dr, y = np.array([-math.sin(t), 0, math.cos(t)]), np.array([math.sin(t), 0, math.cos(t)]), np.array([0, 1, 0])
        w1, hh = a[0].width * unit, a[0].height * unit
        quads = [(shade(a[0], 0, 0.14, False), [dl * w1 + y * hh, y * hh, 0 * y, dl * w1]),
                 (shade(b[0], 0.10, 0, False), [y * hh, dr * w1 + y * hh, dr * w1, 0 * y])]
        eye, target = (0.30, 0.78, 2.35), (0, hh / 2, 0.12)
        ground = [dl * w1, 0 * y, dr * w1, (dl + dr) * w1 * 0.55]
        thick = np.array([0, 0, -0.014])
    cam = view(eye, target)

    def flat(p):
        d = np.array(p, float) - cam[0]
        z = d @ cam[3]
        return np.array([d @ cam[1] / z, -(d @ cam[2]) / z])
    pts = np.array([flat(p) for _, q in quads for p in q])
    lo, hi = pts.min(0), pts.max(0)
    x0, room, tall = W * 0.375, W * 0.605, H * 0.90
    k = min(room / (hi[0] - lo[0]), tall / (hi[1] - lo[1]))
    mid = np.array([x0 + room / 2, H * 0.5])
    P = lambda p: tuple(((flat(p) - (lo + hi) / 2) * k + mid) * Q)
    s = Image.new('L', (W, H), 0)
    ImageDraw.Draw(s).polygon([tuple(np.array(P(np.array(p) + [0, -0.03, 0.03])) / Q) for p in ground], fill=215)
    s = s.filter(ImageFilter.GaussianBlur(46)).resize(canvas.size, Image.BICUBIC)
    canvas.paste((0, 0, 0, 255), (0, 0), s)
    for img, q in quads:                                    # the body's thickness, then the half
        solid = Image.new('RGBA', img.size, (58, 61, 72, 255))
        solid.putalpha(img.getchannel('A'))
        for i in (1, 0.66, 0.33):
            canvas.alpha_composite(warp(solid, [P(p + thick * i) for p in q]))
    for img, q in quads:
        canvas.alpha_composite(warp(img, [P(p) for p in q]))


def lying(canvas, raw):
    w = round(W * 0.80) * Q
    h = round(w * raw.height / raw.width)
    b, r, x, y = 15 * Q, 62 * Q, (W * Q - w) // 2, 455 * Q
    s = Image.new('L', (W, H), 0)
    ImageDraw.Draw(s).rounded_rectangle((x // Q - 20, y // Q + 20, (x + w) // Q + 20, H + 90), 80, fill=190)
    canvas.paste((0, 0, 0, 255), (0, 0), s.filter(ImageFilter.GaussianBlur(50)).resize(canvas.size, Image.BICUBIC))
    d = ImageDraw.Draw(canvas)
    d.rounded_rectangle((x - b - 5, y - b - 5, x + w + b + 5, y + h + b), r + b, fill=(122, 126, 140, 255))
    d.rounded_rectangle((x - b, y - b, x + w + b, y + h + b), r + b, fill=(9, 10, 14, 255))
    scr = raw.resize((w, h), Image.LANCZOS)
    canvas.paste(scr, (x, y), corners(scr.size, r, ('tl', 'tr', 'br', 'bl')))


def lines(d, text, f, room):
    if '\n' in text:
        return [q for part in text.split('\n') for q in lines(d, part, f, room)]
    out, cur = [], ''
    for word in text.split():
        t = (cur + ' ' + word).strip()
        if cur and d.textlength(t, font=f) > room:
            out.append(cur)
            cur = word
        else:
            cur = t
    return out + [cur]


def words(img, title, sub, pro, pose, glow):
    d = ImageDraw.Draw(img)
    light = tuple(round(c * 0.45 + 255 * 0.55) for c in glow)
    p = ImageFont.truetype(BOLD, 42)
    tw = d.textlength(pro, font=p)
    if pose == 'flat':
        f, g = ImageFont.truetype(BOLD, 122), ImageFont.truetype(SEMI, 58)
        d.text((W / 2, 86), title, font=f, fill='white', anchor='ma')
        a = d.textlength(sub, font=g)
        x = (W - a - tw - 108) / 2
        d.text((x, 262), sub, font=g, fill=light)
        d.rounded_rectangle((x + a + 40, 266, x + a + tw + 108, 340), 37, fill='white')
        d.text((x + a + 74 + tw / 2, 303), pro, font=p, fill=(40, 38, 110), anchor='mm')
        return
    size, room, x = 148, W * 0.315, 120
    f = ImageFont.truetype(BOLD, size)
    while any(d.textlength(q, font=f) > room for q in title.split()) or len(lines(d, title, f, room)) > max(2, title.count('\n') + 1):
        size -= 4
        f = ImageFont.truetype(BOLD, size)
    g = ImageFont.truetype(SEMI, 62)
    a, b = lines(d, title, f, room), lines(d, sub, g, room)
    tall = len(a) * size * 1.16 + 34 + len(b) * 82 + 56 + 78
    y = (H - tall) / 2
    for q in a:
        d.text((x, y), q, font=f, fill='white')
        y += size * 1.16
    y += 34
    for q in b:
        d.text((x, y), q, font=g, fill=light)
        y += 82
    y += 56
    d.rounded_rectangle((x, y, x + tw + 68, y + 78), 39, fill='white')
    d.text((x + 34 + tw / 2, y + 39), pro, font=p, fill=(40, 38, 110), anchor='mm')


def main():
    only = sys.argv[4:]                                     # (names: these only)
    raw, out, lang = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3] if len(sys.argv) > 3 else 'en'
    out.mkdir(parents=True, exist_ok=True)
    done = []
    for n, (name, pose, texts, glow) in enumerate(FRAMES, 1):
        if only and name not in only:
            continue
        p = raw / f'{name}.png'
        if not p.exists():
            print('missing', name)
            continue
        im = Image.open(p).convert('RGB')
        if (im.width > im.height) == pose.startswith('laptop'):
            im = im.rotate(90, expand=True)
        c = backdrop(glow, (W * 0.68, H * 0.52) if pose != 'flat' else (W * 0.5, H * 0.35))
        lying(c, im) if pose == 'flat' else halfopen(c, im, pose)
        c = c.convert('RGB').resize((W, H), Image.LANCZOS)
        words(c, *texts.get(lang, texts['en']), PRO.get(lang, PRO['en']), pose, glow)
        c.save(out / f'duo-{n}.png', optimize=True)
        done.append(c)
        print('saved', n, name)
    if done:
        t = [c.resize((951, 669), Image.LANCZOS) for c in done]
        o = Image.new('RGB', (2 * 971 + 20, (len(t) + 1) // 2 * 689 + 20), 'white')
        for i, c in enumerate(t):
            o.paste(c, (20 + i % 2 * 971, 20 + i // 2 * 689))
        o.save(out / 'overview.jpg', quality=90)


if __name__ == '__main__':
    main()
