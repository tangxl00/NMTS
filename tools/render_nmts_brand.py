"""Render NMTS's original book/headphone mark on GitHub-hosted runners only."""
import json
import os
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[1]
PALETTES = {
    'default': ('#183638', '#F8C98A', '#F4F5E8', '#8DD6C3'),
    'dark': ('#101F25', '#F8C98A', '#F4F5E8', '#8DD6C3'),
    'orange': ('#52301F', '#FFBE78', '#FFF1D9', '#E6A56B'),
    'pink': ('#552D42', '#F5B8D3', '#FFF0F4', '#DD90B8'),
    'cyan': ('#123F4A', '#7ED5E6', '#ECFCFF', '#8DD6C3'),
    'purple': ('#392D53', '#C9B2F5', '#F8F2FF', '#B5D7F0'),
    'colorful': ('#253655', '#FFCD81', '#FFF3E1', '#8FDFBE'),
}


def icon(size, foreground=False, variant='default'):
    background, accent, left, right = PALETTES[variant]
    canvas = Image.new('RGBA' if foreground else 'RGB', (1024, 1024),
                       (0, 0, 0, 0) if foreground else background)
    draw = ImageDraw.Draw(canvas)
    # An open book nested in headphones. Geometry avoids platform font dependencies.
    offset = 128 if foreground else 0
    scale = 0.75 if foreground else 1

    def points(values):
        return [(round(x * scale + offset), round(y * scale + offset)) for x, y in values]

    def box(values):
        return tuple(round(v * scale + offset) for v in values)

    draw.arc(box((220, 180, 804, 800)), 180, 360, fill=accent, width=round(52 * scale))
    draw.rounded_rectangle(box((188, 466, 286, 712)), radius=round(40 * scale), fill=accent)
    draw.rounded_rectangle(box((738, 466, 836, 712)), radius=round(40 * scale), fill=accent)
    draw.polygon(points(((326, 408), (490, 458), (490, 768), (326, 716))), fill=left)
    draw.polygon(points(((534, 458), (698, 408), (698, 716), (534, 768))), fill=right)
    return canvas.resize((size, size), Image.Resampling.LANCZOS)


def variant_for(name):
    lowered = name.lower()
    return next((key for key in ('colorful', 'orange', 'pink', 'cyan', 'purple', 'dark')
                 if key in lowered), 'default')


def main():
    if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
        raise SystemExit('Rendering is allowed only on GitHub-hosted Actions runners.')
    assets = ROOT / 'ios/tingshu/tingshu/Resources/Assets.xcassets'
    for asset in assets.glob('*.appiconset'):
        entries = json.loads((asset / 'Contents.json').read_text(encoding='utf-8'))
        for entry in entries.get('images', []):
            if 'filename' not in entry:
                continue
            size = round(float(entry['size'].split('x')[0]) * float(entry['scale'].rstrip('x')))
            icon(size, variant=variant_for(asset.name)).save(asset / entry['filename'])
    res = ROOT / 'android_app/android/app/src/main/res'
    density = {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192}
    for name, size in density.items():
        folder = res / ('mipmap-' + name)
        for path in folder.glob('*.png'):
            foreground = path.stem.endswith('_foreground')
            icon(round(size * 2.25) if foreground else size, foreground,
                 variant_for(path.stem)).save(path)
    for filename in ('logo.png', 'brand_logo.png'):
        target = ROOT / 'android_app/assets' / filename
        if target.exists():
            icon(1024).save(target)
    for target in res.glob('drawable*/tv_banner.png'):
        banner = Image.new('RGB', (320, 180), PALETTES['default'][0])
        banner.paste(icon(180), (70, 0))
        banner.save(target)


if __name__ == '__main__':
    main()
