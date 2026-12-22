"""How a sunflower packs its seeds."""
from math import cos, pi, sin, sqrt

GOLDEN = pi * (3 - sqrt(5))        # about 137.5 degrees
SEEDS = 900


def seed(n):
    """Seed n: one golden angle further, a little further out."""
    r = 13.2 * sqrt(n)
    return 420 + r * cos(n * GOLDEN), 420 + r * sin(n * GOLDEN)


def colour(n):
    t = n / SEEDS
    return f"hsl({48 - 34 * t:.0f} 95% {68 - 24 * t:.0f}%)"


dots = []
for n in range(1, SEEDS):
    x, y = seed(n)
    size = 2.5 + 4.2 * n / SEEDS
    dots.append(f'<circle cx="{x:.1f}" cy="{y:.1f}" '
                f'r="{size:.1f}" fill="{colour(n)}"/>')

with open("index.html", "w") as page:
    page.write('<title>Sunflower</title><body style="margin:0;'
               'background:#10131f;display:grid;height:100vh">'
               '<svg viewBox="0 0 840 840" style="margin:auto;'
               'width:min(96vw,96vh)">' + "".join(dots) + "</svg>")

print(len(dots), "seeds drawn")
