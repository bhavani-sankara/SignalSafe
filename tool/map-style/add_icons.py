"""Adds Signal Safe's own icons (hospital, pharmacy, police, fuel) to the map
sprites in assets/map/sprites, in the same rounded-square look as the rest.

The Protomaps icon set has no hospital, police or fuel icon, and those are the
places a safety app most needs to show. Run once after replacing the sprites:

    python3 tool/map-style/add_icons.py

Running it again replaces the icons, it doesn't add copies.
"""
import json
from pathlib import Path

from PIL import Image, ImageDraw

SPRITES = Path(__file__).resolve().parents[2] / 'assets/map/sprites'
SIZE = 19  # px at 1x, like the other place icons
SS = 16  # draw this many times bigger, then shrink, for smooth edges

# (accent, light fill, dark fill, dark accent)
COLOURS = {
    'hospital': ('#E5484D', '#FDE3E3', '#3A2426', '#D9787A'),
    'pharmacy': ('#2F9E62', '#DDF3E6', '#1F3329', '#6CC092'),
    'police': ('#3F6FD8', '#E0E9FB', '#1F2A40', '#7FA2EC'),
    'fuel': ('#3F6FD8', '#E0E9FB', '#1F2A40', '#7FA2EC'),
}


def draw_icon(name, accent, fill, px):
    s = px * SS
    im = Image.new('RGBA', (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    u = s / 19  # one 1x pixel
    d.rounded_rectangle([0, 0, s - 1, s - 1], radius=5 * u, fill=accent)
    d.rounded_rectangle([u, u, s - 1 - u, s - 1 - u], radius=4 * u, fill=fill)
    c = s / 2
    if name == 'hospital':
        a, b = 1.6 * u, 5 * u
        d.rectangle([c - a, c - b, c + a, c + b], fill=accent)
        d.rectangle([c - b, c - a, c + b, c + a], fill=accent)
    elif name == 'pharmacy':
        # A capsule, tilted, half filled.
        pill = Image.new('RGBA', (s, s), (0, 0, 0, 0))
        p = ImageDraw.Draw(pill)
        w, h = 4.2 * u, 11 * u
        box = [c - w / 2, c - h / 2, c + w / 2, c + h / 2]
        p.rounded_rectangle(box, radius=w / 2, fill=accent)
        p.rounded_rectangle(
            [box[0] + 0.9 * u, box[1] + 0.9 * u, box[2] - 0.9 * u, c],
            radius=w / 2 - 0.9 * u, fill=fill)
        im.alpha_composite(pill.rotate(-45, resample=Image.BICUBIC, center=(c, c)))
    elif name == 'police':
        top, bot, half = c - 5.5 * u, c + 5.8 * u, 4.6 * u
        d.polygon([
            (c, top), (c + half, top + 1.4 * u), (c + half, c + 0.5 * u),
            (c, bot), (c - half, c + 0.5 * u), (c - half, top + 1.4 * u),
        ], fill=accent)
        d.ellipse([c - 1.4 * u, c - 2.2 * u, c + 1.4 * u, c + 0.6 * u], fill=fill)
    elif name == 'fuel':
        x0, y0 = c - 4.5 * u, c - 5.2 * u
        d.rounded_rectangle([x0, y0, x0 + 6 * u, y0 + 10.4 * u], radius=u, fill=accent)
        d.rectangle([x0 + 1.2 * u, y0 + 1.3 * u, x0 + 4.8 * u, y0 + 4 * u], fill=fill)
        # The hose.
        hx = x0 + 6 * u
        d.line([(hx, y0 + 3 * u), (hx + 1.8 * u, y0 + 4.5 * u),
                (hx + 1.8 * u, y0 + 8.5 * u), (hx + 3 * u, y0 + 8.5 * u),
                (hx + 3 * u, y0 + 2.2 * u)], fill=accent, width=round(1.1 * u), joint='curve')
    return im.resize((px, px), Image.LANCZOS)


def update(look, ratio):
    stem = f'{look}@2x' if ratio == 2 else look
    png, js = SPRITES / f'{stem}.png', SPRITES / f'{stem}.json'
    sheet = Image.open(png).convert('RGBA')
    index = json.loads(js.read_text())
    px = SIZE * ratio
    # Keep the sheet's original part; our icons go in one row below it.
    base_h = max(
        (v['y'] + v['height'] for k, v in index.items() if k not in COLOURS),
        default=0)
    out = Image.new('RGBA', (max(sheet.width, px * len(COLOURS)), base_h + px), (0, 0, 0, 0))
    out.alpha_composite(sheet.crop((0, 0, sheet.width, base_h)))
    for i, (name, (accent, lfill, dfill, daccent)) in enumerate(COLOURS.items()):
        icon = draw_icon(name, accent if look == 'light' else daccent,
                         lfill if look == 'light' else dfill, px)
        out.alpha_composite(icon, (i * px, base_h))
        index[name] = {'height': px, 'pixelRatio': ratio, 'width': px, 'x': i * px, 'y': base_h}
    out.save(png, optimize=True)
    js.write_text(json.dumps(index, sort_keys=True, separators=(',', ':')))


for look in ('light', 'dark'):
    for ratio in (1, 2):
        update(look, ratio)
print('Added', ', '.join(COLOURS), 'to the light and dark sprites')
