"""Paints Cairn's morning: Tarn's clouds at dawn, hills, and a stack of stones to find the way by.
Run with: uv run --with numpy,scipy,pillow art.py Resources"""
import sys
import numpy as np
from PIL import Image, ImageDraw, ImageFilter
from scipy.ndimage import gaussian_filter, map_coordinates

def noise(h, w, cell, seed):
    r = np.random.default_rng(seed)
    grid = r.random((int(h / cell) + 3, int(w / cell) + 3))
    y, x = np.mgrid[0:h, 0:w] / cell
    return map_coordinates(grid, [y, x], order=3, mode="reflect")

def fbm(h, w, cell, seed, octaves=5, gain=0.5):
    total, amp, norm = np.zeros((h, w)), 1.0, 0.0
    for i in range(octaves):
        total += amp * noise(h, w, cell / 2**i, seed + i)
        norm += amp
        amp *= gain
    return total / norm

def hexc(s): return np.array([int(s[i:i+2], 16) for i in (0, 2, 4)], float)

def blend(img, colour, mask): return img * (1 - mask[..., None]) + colour * mask[..., None]

def toned(shade, steps):
    colour = np.zeros((*shade.shape, 3))
    for limit, tint in steps: colour[shade > limit] = hexc(tint)
    return colour

def cloud(img, blobs, seed, s, far):
    """A union of soft puffs, pushed around by noise so the edges look brushed rather than round."""
    h, w = img.shape[:2]
    y, x = np.mgrid[0:h, 0:w].astype(float)
    wx = (fbm(h, w, 150 * s, seed) - .5) * 190 * s + (fbm(h, w, 34 * s, seed + 9) - .5) * 46 * s
    wy = (fbm(h, w, 130 * s, seed + 20) - .5) * 120 * s + (fbm(h, w, 30 * s, seed + 31) - .5) * 34 * s
    body, light = np.full((h, w), -9.0), np.zeros((h, w))
    for cx, cy, rx, ry in blobs:
        dx, dy = (x + wx - cx * w) / (rx * h), (y + wy - cy * h) / (ry * h)
        d = 1 - np.sqrt(dx * dx + dy * dy)
        light = np.where(d > body, dx * .6 - dy * .85, light)
        body = np.maximum(body, d)
    shade = light + (fbm(h, w, 70 * s, seed + 5, 4) - .5) * 1.5
    colour = toned(shade, [(-9, "7FA9A8"), (-.42, "B4C4BA"), (-.02, "E6D3BC"), (.3, "F8E6CF"), (.78, "FFF6E6")])
    colour[(np.abs(gaussian_filter(shade, 5 * s) - .3) < .012) & (body > .1)] = hexc("EE9F78")
    if far: colour = colour * .5 + img * .5
    return blend(img, colour, gaussian_filter((body > 0).astype(float), .8 * s))

def hill(img, base, height, cell, seed, s, tints):
    """A ridge with light catching its right-hand slopes."""
    h, w = img.shape[:2]
    ridge = base + (fbm(4, w, cell * s, seed, 6, .45)[1] - .5) * height
    y, x = np.mgrid[0:h, 0:w].astype(float)
    depth = y / h - ridge[None, :]
    slope = gaussian_filter(np.gradient(ridge), 9 * s) * w * 1.3
    shade = slope[None, :] * np.exp(-depth * 5) + (fbm(h, w, 90 * s, seed + 7) - .5) * 1.7 - depth * 1.2
    return blend(img, toned(shade, list(zip((-9, -.3, .12, .42), tints))), gaussian_filter((depth > 0).astype(float), .7 * s))

def stones(img, stack, seed, s):
    """Flat stones, each a rounded slab with a lit top right and a dark underside."""
    h, w = img.shape[:2]
    y, x = np.mgrid[0:h, 0:w].astype(float)
    for i, (cx, cy, rx, ry, tilt, tints) in enumerate(stack):
        wob = (fbm(h, w, 60 * s * max(rx, .05) * 12, seed + i * 13, 3) - .5)
        c, sn = np.cos(tilt), np.sin(tilt)
        px, py = x - cx * w, y - cy * h
        u, v = (px * c + py * sn) / (rx * h), (-px * sn + py * c) / (ry * h)
        d = 1 - (np.abs(u) ** 2.5 + np.abs(v) ** 2.3) ** (1 / 2.4) + wob * .16
        shade = u * .45 - v * .75 + (fbm(h, w, 38 * s, seed + i * 7 + 3, 4) - .5) * 1.0
        colour = toned(shade, list(zip((-9, -.42, .05, .5), tints)))
        edge = gaussian_filter((d > 0).astype(float), .7 * s)
        rim = gaussian_filter((d > -.012 / max(ry, .02) * .06).astype(float), .7 * s)
        img = blend(img, hexc("173B40"), rim)
        img = blend(img, colour, edge)
    return img

SLATE = ("2C5054", "4C7472", "8FAAA0", "DCD8C2")
SAND = ("7B5B4E", "B07F62", "E0AE82", "FBDDB4")
MOSS = ("28524A", "447A63", "83A67C", "D3D5A4")
CORAL = ("8E3F30", "C65A3D", "EC8259", "FFC49A")
CREAM = ("8C8A7C", "BDB7A2", "E6DCC2", "FFF7E4")

def cairn(cx, ground, size, aspect):
    """Stones from the ground up: how wide, how tall, how far off centre, and how tilted."""
    y, out = ground, []
    for rx, ry, dx, tilt, tints in [(.30, .078, 0, .02, SLATE), (.235, .066, .016, -.05, SAND), (.18, .055, -.014, .06, MOSS), (.135, .05, .012, -.07, CREAM), (.088, .04, -.004, .1, SLATE), (.052, .036, .006, -.08, CORAL)]:
        y -= ry * size
        out.append((cx + dx * size / aspect, y, rx * size, ry * size, tilt, tints))
        y -= ry * size * .8
    return out

def paint(w, h, out, clouds, hills, stack, stops=(0, .42, .78, 1)):
    s = h / 900
    y = np.linspace(0, 1, h)[:, None]
    tints = [hexc(c) for c in ("11474F", "2B7F80", "E9B48A", "F9D9AC")]
    img = np.repeat(np.stack([np.interp(y, stops, [t[i] for t in tints]) for i in range(3)], -1), w, axis=1)
    for i, (blobs, far) in enumerate(clouds): img = cloud(img, blobs, 40 + i * 50, s, far)
    for base, height, cell, seed, tints in hills: img = hill(img, base, height, cell, seed, s, tints)
    img = stones(img, stack, 300, s)
    img += np.random.default_rng(7).normal(0, 3, (h, w))[..., None]
    Image.fromarray(np.clip(img, 0, 255).astype("uint8")).save(out, quality=93)

FAR = ("4F9290", "5FA19A", "82B3A5", "B5C7AE")
MID = ("1F6163", "2C7270", "478A7E", "86AE8C")
NEAR = ("0F3A40", "164A4C", "235E58", "4B8268")

def icon(path):
    n, inset, radius, face = 2048, 200, 372, 1648
    paint(face, face, path, [([(.08, .60, .30, .09), (.30, .63, .26, .07)], False), ([(.94, .50, .26, .08), (1.04, .55, .3, .12)], False)],
          [(.74, .10, 420, 21, FAR), (.86, .10, 300, 5, NEAR)], cairn(.5, .875, 1.22, 1))
    mask = Image.new("L", (n * 2, n * 2))
    ImageDraw.Draw(mask).rounded_rectangle([inset * 2, inset * 2, (n - inset) * 2, (n - inset) * 2], radius * 2, fill=255)
    mask = mask.resize((n, n), Image.LANCZOS)
    shadow = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    shadow.putalpha(mask.filter(ImageFilter.GaussianBlur(26)).point(lambda v: int(v * .3)))
    tile = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    tile.paste(shadow, (0, 22), shadow)
    front = Image.new("RGBA", (n, n)); front.paste(Image.open(path), (inset, inset))
    tile.paste(front, (0, 0), mask)
    tile.resize((1024, 1024), Image.LANCZOS).save(path)

if __name__ == "__main__":
    out = sys.argv[1]
    clouds = [([(.36, .70, .22, .06), (.48, .67, .28, .07), (.60, .71, .2, .05)], True), ([(.93, .46, .30, .13), (1.02, .42, .34, .2)], False), ([(.0, .80, .34, .16), (.12, .84, .30, .12)], False), ([(.70, .16, .2, .03), (.78, .19, .24, .035)], True)]
    hills = [(.80, .16, 620, 21, FAR), (.88, .14, 460, 33, MID), (.955, .10, 380, 5, NEAR)]
    # Words go on the left of this one, so the sky stays dark and empty there.
    paint(2400, 900, f"{out}/sky.jpg", [([(.50, .76, .2, .05), (.58, .73, .26, .06), (.66, .77, .2, .05)], True), clouds[1], clouds[3]], hills, cairn(.80, .95, .98, 2400 / 900), (0, .64, .84, 1))
    paint(2560, 1600, f"{out}/sky-full.jpg", clouds, hills, cairn(.76, .95, .80, 1.6))
    icon(f"{out}/icon.png")
