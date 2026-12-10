"""Makes the built-in pictures of the picture speed test and writes them into
the plugin's benchmark-pictures folder.

    python3 make.py [--check]

The screenshots are HTML pages (pages/) rendered by the browser tool's
Chrome (render.mjs; `browser` must be on the PATH), the photo comes from
photo.py. Every picture is then encoded here with Pillow: PNG with zlib at
its best compression, in the colour type the test needs (RGB, or RGBA for
the window with its shadow), JPEG at quality 85 with 4:2:0 chroma, as a
camera or a Mac saves one. --check only lists the files in the plugin
folder with their sizes and colour types and checks the total.

The list below must match PictureBench.PICTURES in picturebench.lua; the
plugin's tests check that every file there is listed and within the cap.
"""

import io
import json
import os
import subprocess
import sys
import tempfile

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
PAGES = os.path.join(HERE, 'pages')
OUT = os.path.normpath(os.path.join(HERE, '..', '..', 'kobodraw.koplugin', 'benchmark-pictures'))
# All the pictures together, in bytes: the plugin's zip ships them.
LIMIT = 4 * 1024 * 1024
JPEG_QUALITY = 85

# file, page (or None for the photo), CSS width and height, device pixel
# ratio, colour type of the file, see-through background.
PICTURES = [
    ('text-editor.png', 'text-editor.html', 640, 163, 2, 'RGB', False),
    ('code-editor.png', 'code-editor.html', 1280, 800, 1, 'RGB', False),
    ('terminal.png', 'terminal.html', 640, 400, 2, 'RGB', False),
    ('docs-page.png', 'docs-page.html', 1440, 900, 1, 'RGB', False),
    ('mac-screen.png', 'mac-screen.html', 1280, 800, 2, 'RGB', False),
    ('mac-screen-16in.png', 'mac-screen-16in.html', 1728, 1117, 2, 'RGB', False),
    ('window-shadow.png', 'window-shadow.html', 800, 550, 2, 'RGBA', True),
    ('photo.jpg', None, 1600, 1200, 1, 'RGB', False),
    ('web-page.jpg', 'web-page.html', 1440, 900, 1, 'RGB', False),
]


def png_colour_type(data):
    names = {0: 'grey', 2: 'RGB', 3: 'palette', 4: 'grey+alpha', 6: 'RGBA'}
    return '%s %d bit' % (names.get(data[25], '?'), data[24])


def describe(name, data):
    im = Image.open(io.BytesIO(data))
    if name.endswith('.png'):
        kind = 'PNG ' + png_colour_type(data)
    else:
        kind = 'JPEG %s' % im.mode
    return '%-22s %5dx%-5d %-16s %6.0f KB' % (name, im.width, im.height, kind, len(data) / 1024)


def check():
    total = 0
    for name, *_ in PICTURES:
        data = open(os.path.join(OUT, name), 'rb').read()
        total += len(data)
        print(describe(name, data))
    extra = sorted(set(os.listdir(OUT)) - {p[0] for p in PICTURES})
    print('total %.0f KB of at most %.0f KB' % (total / 1024, LIMIT / 1024))
    if extra:
        print('not listed:', ', '.join(extra))
    return total <= LIMIT and not extra


def render(build):
    jobs = [{'page': page, 'out': name.rsplit('.', 1)[0] + '.png', 'width': w, 'height': h, 'scale': scale,
             'transparent': transparent}
            for name, page, w, h, scale, _, transparent in PICTURES if page]
    subprocess.run(['browser', 'run', os.path.join(HERE, 'render.mjs'), '--no-human', PAGES, build, json.dumps(jobs)],
                   check=True, timeout=600)


def main():
    if '--check' in sys.argv:
        sys.exit(0 if check() else 1)
    os.makedirs(OUT, exist_ok=True)
    with tempfile.TemporaryDirectory() as build:
        render(build)
        subprocess.run([sys.executable, '-I', os.path.join(HERE, 'photo.py'), os.path.join(build, 'photo.png')],
                       check=True)
        for name, page, w, h, scale, mode, _ in PICTURES:
            im = Image.open(os.path.join(build, name.rsplit('.', 1)[0] + '.png'))
            assert im.size == (w * scale, h * scale), (name, im.size)
            im = im.convert(mode)
            out = io.BytesIO()
            if name.endswith('.png'):
                # A Retina capture says 144 dpi, as macOS writes it.
                im.save(out, 'PNG', optimize=True, dpi=(72 * scale, 72 * scale))
            else:
                im.save(out, 'JPEG', quality=JPEG_QUALITY, subsampling=2)
            with open(os.path.join(OUT, name), 'wb') as f:
                f.write(out.getvalue())
    sys.exit(0 if check() else 1)


if __name__ == '__main__':
    main()
