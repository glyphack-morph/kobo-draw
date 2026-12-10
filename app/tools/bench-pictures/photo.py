"""A photo-like picture made from noise: a late afternoon sky with clouds and
a low sun, hills fading into the haze, trees on a ridge and grass in front,
softened like a lens does and with the grain of a camera sensor.

    python3 photo.py OUT.png [width height]

Writes a lossless PNG; make.py saves it as JPEG. Seeded, so every run gives
the same pixels (with the same numpy and Pillow).
"""

import sys

import numpy as np
from PIL import Image, ImageFilter


def fbm(rng, w, h, base, octaves, gain=0.5):
    """Fractal noise in 0..1: random grids from base cells wide, each octave
    twice as fine and `gain` as strong, upsampled smoothly."""
    total = np.zeros((h, w), np.float32)
    amp, norm = 1.0, 0.0
    cells = base
    for _ in range(octaves):
        gw, gh = max(2, int(w / cells) + 2), max(2, int(h / cells) + 2)
        grid = Image.fromarray(rng.random((gh, gw)).astype(np.float32), 'F')
        layer = np.asarray(grid.resize((w, h), Image.BICUBIC), np.float32)
        total += amp * layer
        norm += amp
        amp *= gain
        cells = max(1, cells / 2)
    return np.clip(total / norm, 0, 1)


def ridge(rng, w, base, amp, cells, octaves):
    """A hill line: y in 0..1 for each x."""
    n = fbm(rng, w, 1, cells, octaves)[0]
    return base - amp * (n - 0.5) * 2


def smoothstep(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def mix(a, b, t):
    t = t[..., None] if np.ndim(t) == 2 else t
    return a * (1 - t) + b * t


def make(w, h, seed=2026):
    rng = np.random.default_rng(seed)
    ys = (np.arange(h, dtype=np.float32) / h)[:, None] * np.ones((1, w), np.float32)
    xs = (np.arange(w, dtype=np.float32) / w)[None, :] * np.ones((h, 1), np.float32)

    # Sky: deep blue above, warm haze at the horizon, a glow round the sun.
    top, horizon = np.array([46, 92, 164], np.float32), np.array([236, 206, 168], np.float32)
    sky = mix(top, horizon, smoothstep(0.0, 0.62, ys) ** 1.3)
    sx, sy = 0.71, 0.46
    d = np.sqrt(((xs - sx) * w / h) ** 2 + (ys - sy) ** 2)
    glow = np.exp(-d * 5.5)[..., None]
    sky = sky + glow * np.array([70, 48, 18], np.float32) + np.exp(-d * 40)[..., None] * 120

    # Clouds: soft fractal noise, thinner towards the horizon, lit from the
    # sun's side.
    n = fbm(rng, w, h, 260, 6)
    stretch = fbm(rng, w, h, 90, 4)
    density = smoothstep(0.52, 0.78, n * 0.85 + stretch * 0.15) * (1 - smoothstep(0.30, 0.55, ys))
    lit = np.clip(0.55 + (xs - 0.4) * 0.6 + (n - 0.5), 0, 1)
    cloud = mix(np.array([150, 150, 172], np.float32), np.array([255, 243, 228], np.float32), lit)
    img = mix(sky, cloud, density * 0.92)

    # Hills from far to near: each one hazier the further away it is.
    layers = [
        (0.56, 0.05, 420, np.array([118, 128, 156], np.float32), 0.70),
        (0.60, 0.06, 300, np.array([92, 112, 118], np.float32), 0.50),
        (0.67, 0.07, 260, np.array([70, 98, 66], np.float32), 0.25),
        (0.78, 0.06, 380, np.array([86, 118, 52], np.float32), 0.06),
    ]
    haze_colour = np.array([214, 196, 170], np.float32)
    texture = fbm(rng, w, h, 40, 6, 0.6)
    fine = fbm(rng, w, h, 6, 3, 0.7)
    ridges = []
    for i, (base, amp, cells, colour, haze) in enumerate(layers):
        r = ridge(rng, w, base, amp, cells, 6)
        ridges.append(r)
        below = ys >= r[None, :]
        depth = np.clip((ys - r[None, :]) * 6, 0, 1)
        shade = 0.82 + 0.36 * (texture - 0.5) + 0.18 * depth
        if i >= 2:
            shade = shade + 0.25 * (fine - 0.5)
        c = colour[None, None, :] * shade[..., None]
        c = mix(c, haze_colour, np.full((h, w), haze, np.float32))
        img = np.where(below[..., None], c, img)

    # Trees along the third ridge: dark round crowns of different sizes.
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    r3 = ridges[2]
    trees = np.zeros((h, w), np.float32)
    for _ in range(70):
        tx = rng.random() * w
        ty = r3[int(tx) % w] * h + rng.random() * 0.02 * h
        rr = 6 + rng.random() * 16
        trees = np.maximum(trees, smoothstep(rr, rr * 0.6, np.sqrt((xx - tx) ** 2 + ((yy - ty) * 1.25) ** 2)))
    tree_colour = np.array([38, 58, 34], np.float32)[None, None, :] * (0.8 + 0.5 * fine[..., None])
    behind = ys < ridges[3][None, :]
    img = np.where((trees > 0)[..., None] & behind[..., None], mix(img, tree_colour, trees), img)

    # Grass in front: short vertical streaks, darker lower down.
    streaks = np.asarray(Image.fromarray(rng.random((h // 3 + 1, w)).astype(np.float32), 'F')
                         .resize((w, h), Image.BICUBIC), np.float32)
    front = ys >= ridges[3][None, :]
    grass = 0.85 + 0.3 * (streaks - 0.5) - 0.35 * smoothstep(0.8, 1.0, ys)
    img = np.where(front[..., None], img * grass[..., None], img)

    # The lens: a little soft, darker corners; then the sensor's grain.
    vignette = 1 - 0.28 * smoothstep(0.45, 1.0, np.sqrt(((xs - 0.5) * 1.3) ** 2 + (ys - 0.5) ** 2) * 1.6)
    img = img * vignette[..., None]
    out = Image.fromarray(np.clip(img, 0, 255).astype(np.uint8), 'RGB').filter(ImageFilter.GaussianBlur(0.9))
    arr = np.asarray(out, np.float32)
    grain = rng.normal(0, 3.2, (h, w, 1)).astype(np.float32) + rng.normal(0, 1.6, (h, w, 3)).astype(np.float32)
    arr = arr + grain
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), 'RGB')


if __name__ == '__main__':
    out = sys.argv[1]
    w, h = (int(sys.argv[2]), int(sys.argv[3])) if len(sys.argv) > 3 else (1600, 1200)
    make(w, h).save(out)
