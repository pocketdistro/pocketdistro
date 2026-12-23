"""The App Store pictures with Pro (store/listing-pro-draft.md): iPhone and iPad, one set per language.

Usage: python scripts/compose-store.py <iphone raw> <ipad raw> <older iphone raw or -> <out>
Output: <out>/<lang>/{iphone,ipad}-N.png (iPhone 1320x2868, iPad 2064x2752), overview-<lang>-*.png.
Raw iPad pictures of the Desktop come upright from simctl although the iPad lies on its side: turned here.
"""
import importlib.util
import sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter, ImageFont

spec = importlib.util.spec_from_file_location('cs', Path(__file__).with_name('compose-screens.py'))
cs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cs)

SIZE = {'iphone': (1320, 2868), 'ipad': (2064, 2752)}
# frame: ((iphone pictures), (ipad pictures), Pro?, {language: (headline, subline)})
FRAMES = [
    (('ipad:desk', 'iphone:shell'), ('ipad:desk', 'iphone:shell'), {'en': 'Desktop: Pocket Distro Pro', 'tr': 'Masaüstü: Pocket Distro Pro'},
     {'en': ('Real Linux in your pocket', 'A terminal, and a desktop with windows'), 'tr': ('Cebinde gerçek Linux', 'Terminal ve pencereli bir masaüstü')}),
    (('iphone:sheet',), ('ipad:desk',), True,
     {'en': ('Linux programs in windows', 'Made for touch'), 'tr': ('Linux programları pencerelerde', 'Dokunmak için yapıldı')}),
    (('iphone:code',), ('ipad:code',), True,
     {'en': ('Write it, run it, see it', 'Python on your own device'), 'tr': ('Yaz, çalıştır, gör', 'Python kendi cihazında')}),
    (('iphone:side-vscode', 'iphone:side-sheet', 'iphone:side-code'), ('ipad:vscode',), True,
     {'en': ('Work like on a computer', 'VS Code beside your programs'), 'tr': ('Bilgisayar gibi çalış', 'Programlarının yanında VS Code')}),
    (('phone:agent',), ('phone:agent',), False,
     {'en': ('Your coding agent beside you', 'In the terminal, free'), 'tr': ('Kodlama ajanın yanında', 'Terminalde, ücretsiz')}),
    (('old:distros',), ('oldpad:distros',), False,
     {'en': ('Eight distributions', 'Official images, checked before use'), 'tr': ('Sekiz dağıtım', 'Resmi imajlar, kullanılmadan önce doğrulanır')}),
    (('old:programs',), ('oldpad:programs',), False,
     {'en': ('Developer tools in one tap', 'Official builds, unchanged'), 'tr': ('Geliştirici araçları tek dokunuşla', 'Resmi sürümler, değiştirilmeden')}),
    (('old:keys',), ('oldpad:keys',), False,
     {'en': ('Made for the phone', 'Key row, Shortcuts and Siri'), 'tr': ('Telefon için yapıldı', 'Tuş sırası, Kestirmeler ve Siri')}),
]


def device(shot, w, r):
    """The picture `w` wide in a dark rim with a shadow; returns (image, padding)."""
    h = round(w * shot.height / shot.width)
    b, pad = max(8, round(w * 0.012)), 90
    out = Image.new('RGBA', (w + 2 * pad, h + 2 * pad))
    sh = Image.new('RGBA', out.size)
    ImageDraw.Draw(sh).rounded_rectangle((pad - b, pad + 14, w + pad + b, h + pad + b + 22), r + b, fill=(6, 8, 30, 170))
    out.alpha_composite(sh.filter(ImageFilter.GaussianBlur(34)))
    ImageDraw.Draw(out).rounded_rectangle((pad - b, pad - b, w + pad + b, h + pad + b), r + b, fill=(16, 16, 22, 255))
    out.alpha_composite(cs.rounded(shot.convert('RGB').resize((w, h), Image.LANCZOS), r), (pad, pad))
    return out, pad


def put(canvas, shot, x, y, w, r):
    d, pad = device(shot, w, r)
    canvas.paste(d, (x - pad, y - pad), d)


def frame(kind, shots, pro, title, sub, dark):
    w, h = SIZE[kind]
    k = w / 1320
    c = (cs.gradient((24, 30, 78), (84, 60, 196), w, h) if dark else cs.gradient((74, 112, 246), (120, 92, 242), w, h)).convert('RGBA')
    d = ImageDraw.Draw(c)
    y = round(150 * k if kind == 'iphone' else 120 * k)
    f = ImageFont.truetype(cs.BOLD, round(104 * k))
    while d.textlength(title, font=f) > w * 0.9:
        f = ImageFont.truetype(cs.BOLD, f.size - 3)
    d.text((w / 2, y), title, font=f, fill='white', anchor='ma')
    y += round(f.size * 1.38)
    g = ImageFont.truetype(cs.SEMI, round(54 * k))
    while d.textlength(sub, font=g) > w * 0.86:
        g = ImageFont.truetype(cs.SEMI, g.size - 2)
    d.text((w / 2, y), sub, font=g, fill=(228, 231, 255), anchor='ma')
    y += round(g.size * 1.75)
    if pro:
        t, p = pro if isinstance(pro, str) else 'Pocket Distro Pro', ImageFont.truetype(cs.BOLD, round(42 * k))
        tw = d.textlength(t, font=p)
        d.rounded_rectangle((w / 2 - tw / 2 - 34 * k, y, w / 2 + tw / 2 + 34 * k, y + 78 * k), 39 * k, fill='white')
        d.text((w / 2, y + 39 * k), t, font=p, fill=(58, 48, 160), anchor='mm')
        y += round(78 * k)
    y += round(70 * k)
    room, a = h - y - round(70 * k), shots[0]
    if kind == 'iphone' and len(shots) == 3:                 # iPhones on their side, one above the other
        ww = round(w * 0.95)
        ih = round(ww * a.height / a.width)
        gap = max(round(30 * k), (room - 3 * ih) // 3)
        for i, s in enumerate(shots):
            put(c, s, (w - ww) // 2, y + i * (ih + gap), ww, round(60 * k))
    elif a.width > a.height and len(shots) > 1:              # the iPad behind, the iPhone in front
        ww = round(w * (1.32 if kind == 'iphone' else 0.94))
        put(c, a, round(w * 0.05 if kind == 'iphone' else w * 0.03), y, ww, round(30 * k))
        ph = round(w * (0.60 if kind == 'iphone' else 0.36))
        ih = round(ph * shots[1].height / shots[1].width)
        put(c, shots[1], round(w * 0.34) if kind == 'iphone' else round(w * 0.58), min(y + round(ww * 0.42), h - ih - round(60 * k)), ph, round(76 * k))
    elif a.width > a.height:                                 # an iPad on its side
        ww = round(w * 0.92) if kind == 'ipad' else round(w * 1.55)
        ih = round(ww * a.height / a.width)
        put(c, a, (w - ww) // 2 if kind == 'ipad' else round(w * 0.06), y + max(0, (room - ih) // 3), ww, round(30 * k))
    elif len(shots) > 1:                                     # two iPhones, one behind the other
        ww = round(w * 0.62)
        put(c, shots[1], w - ww - round(w * 0.05), y, ww, round(76 * k))
        put(c, a, round(w * 0.05), y + round(330 * k), ww, round(76 * k))
    else:
        ww = min(round(w * 0.84), round(room * a.width / a.height))
        put(c, a, (w - ww) // 2, y, ww, round(90 * k * ww / (w * 0.84)) if a.height > 1.6 * a.width else round(40 * k))
    return c.convert('RGB')


def main():
    iphone, ipad, old, out = (Path(a) for a in sys.argv[1:5])
    where = {'iphone': iphone, 'ipad': ipad, 'old': old / 'iphone', 'oldpad': old / 'ipad', 'phone': old / 'phone'}

    def load(name):
        a, b = name.split(':')
        p = where[a] / f'{b}.png'
        if not p.exists():
            return None
        im = Image.open(p).convert('RGB')
        if a == 'oldpad' and b in ('distros', 'programs'):   # the sheet itself: around it there is only the dimmed terminal
            im = im.crop((456, 716, 1608, 2040))
        return im.rotate(90, expand=True) if (a == 'ipad' or b.startswith('side-')) and im.height > im.width else im   # (the simulator turned: stored upright)

    for lang in ('en', 'tr'):
        (out / lang).mkdir(parents=True, exist_ok=True)
        for kind in SIZE:
            done = []
            for n, (ph, pd, pro, words) in enumerate(FRAMES, 1):
                shots = [load(s) for s in (ph if kind == 'iphone' else pd)]
                if None in shots:
                    print('missing', kind, n, ph if kind == 'iphone' else pd)
                    continue
                im = frame(kind, shots, pro[lang] if isinstance(pro, dict) else pro, *words[lang], dark=n % 2 == 1)
                im.save(out / lang / f'{kind}-{n}.png', optimize=True)
                done.append(im)
            if done:
                t = [i.resize((round(i.width * 900 / i.height), 900), Image.LANCZOS) for i in done]
                o = Image.new('RGB', (sum(i.width + 20 for i in t) + 20, 940), 'white')
                x = 20
                for i in t:
                    o.paste(i, (x, 20))
                    x += i.width + 20
                o.save(out / f'overview-{lang}-{kind}.png')


if __name__ == '__main__':
    main()
