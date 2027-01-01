"""Render the provisional cream mascot assets on GitHub hosted runners only."""
import io
import json
import os
from functools import lru_cache
from pathlib import Path
from xml.etree import ElementTree as ET

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
PALETTES = {
    'default': '#F4D67A',
    'dark': '#333C36',
    'orange': '#F1B76C',
    'pink': '#F2CDD5',
    'cyan': '#BDE4DD',
    'purple': '#D7CCED',
    'colorful': '#D4DF9C',
}


@lru_cache(maxsize=None)
def master(foreground=False, variant='default'):
    import cairosvg

    svg = ET.fromstring((ROOT / 'docs/branding/nmts-cream.svg').read_bytes())
    background = svg.find('{http://www.w3.org/2000/svg}rect')
    if foreground:
        svg.remove(background)
    else:
        background.set('rx', '0')
        background.set('fill', PALETTES[variant])
    png = cairosvg.svg2png(bytestring=ET.tostring(svg), output_width=1024, output_height=1024)
    art = Image.open(io.BytesIO(png)).convert('RGBA')
    if foreground:
        # Keep the cow, horse, headphones and book inside adaptive icon masks.
        safe = Image.new('RGBA', (1024, 1024), (0, 0, 0, 0))
        inset = art.resize((778, 778), Image.Resampling.LANCZOS)
        safe.alpha_composite(inset, (123, 123))
        return safe
    return art.convert('RGB')


def icon(size, foreground=False, variant='default'):
    return master(foreground, variant).resize((size, size), Image.Resampling.LANCZOS)


def variant_for(name):
    lowered = name.lower()
    return next((key for key in ('colorful', 'orange', 'pink', 'cyan', 'purple', 'dark')
                 if key in lowered), 'default')


def main():
    if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
        raise SystemExit('Rendering is allowed only on GitHub hosted Actions runners.')
    assets = ROOT / 'ios/tingshu/tingshu/Resources/Assets.xcassets'
    for asset in assets.iterdir():
        if not (asset.name.endswith('.appiconset') or asset.name.startswith('IconThumb')):
            continue
        entries = json.loads((asset / 'Contents.json').read_text(encoding='utf-8'))
        for entry in entries.get('images', []):
            if 'filename' not in entry:
                continue
            size = (round(float(entry['size'].split('x')[0]) * float(entry['scale'].rstrip('x')))
                    if 'size' in entry else int(Path(entry['filename']).stem.split('-')[-1]))
            icon(size, variant=variant_for(asset.name)).save(asset / entry['filename'])
    mark = assets / 'NMTSMark.imageset'
    mark.mkdir(exist_ok=True)
    icon(1024).save(mark / 'nmts-mark.png')
    (mark / 'Contents.json').write_text(json.dumps({
        'images': [{'filename': 'nmts-mark.png', 'idiom': 'universal'}],
        'info': {'author': 'xcode', 'version': 1}
    }), encoding='utf-8')
    res = ROOT / 'android_app/android/app/src/main/res'
    density = {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192}
    for name, size in density.items():
        for path in (res / ('mipmap-' + name)).glob('*.png'):
            foreground = path.stem.endswith('_foreground')
            icon(round(size * 2.25) if foreground else size, foreground,
                 variant_for(path.stem)).save(path)
    for filename in ('logo.png', 'brand_logo.png'):
        target = ROOT / 'android_app/assets' / filename
        if target.exists():
            icon(1024).save(target)
    for target in res.glob('drawable*/tv_banner.png'):
        banner = Image.new('RGB', (320, 180), PALETTES['default'])
        banner.paste(icon(180), (70, 0))
        banner.save(target)
    print('Rendered the provisional NMTS cream mascot for both clients on ' + os.environ['GITHUB_SHA'])


if __name__ == '__main__':
    main()
