"""Render a logo presentation only on GitHub hosted runners; retain the PNG remotely."""
import io
import os
from pathlib import Path
import cairosvg
from PIL import Image, ImageDraw, ImageFont


def main():
    if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
        raise SystemExit('Logo rendering must run on GitHub hosted runners.')
    root = Path(__file__).resolve().parents[1]
    source = (root / 'docs/branding/nmts-logo-d.svg').read_text(encoding='utf-8')
    image = Image.new('RGB', (2200, 1400), '#F7F5F0')
    draw = ImageDraw.Draw(image)
    font_path = '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc'
    bold_path = '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc'
    def font(size, bold=False): return ImageFont.truetype(bold_path if bold else font_path, size)
    def text(x, y, value, size=24, fill='#24343A', bold=False):
        draw.text((x, y), value, font=font(size, bold), fill=fill)
    def icon(size, dark=False):
        svg = source
        if dark:
            svg = svg.replace('#F0EDE5', '#172B32').replace('#24343A', '#F0EDE5').replace('#D85E4E', '#ED9A84')
        return Image.open(io.BytesIO(cairosvg.svg2png(bytestring=svg.encode(), output_width=size, output_height=size))).convert('RGBA')
    def paste_icon(x, y, size, dark=False):
        art = icon(size, dark)
        image.paste(art, (x, y), art)
    text(100, 66, '牛马听书', 60, bold=True)
    text(102, 152, 'D · NM 声纹书签', 30, '#6C7772')
    text(1580, 107, 'LOGO CONCEPT / 01', 24, '#78847B')
    cards = [(100, 260, 725, 1000), (785, 260, 1410, 1000), (1470, 260, 2100, 1000)]
    for x1, y1, x2, y2 in cards:
        draw.rounded_rectangle((x1, y1, x2, y2), radius=38, fill='#FFFFFF', outline='#E4E7DF', width=2)
    paste_icon(180, 338, 465)
    paste_icon(865, 338, 465, True)
    text(158, 853, '01  浅色主标', 29, bold=True)
    text(158, 908, '暖白 × 深墨 × 砖红', 23, '#768279')
    text(843, 853, '02  深色版本', 29, bold=True)
    text(843, 908, '保留同一轮廓，提升暗色辨识度', 23, '#768279')
    draw.rounded_rectangle((1556, 302, 2014, 880), radius=62, fill='#192F34', outline='#0E2025', width=11)
    draw.rounded_rectangle((1709, 321, 1861, 351), radius=16, fill='#0E2025')
    text(1590, 380, '09:41', 22, '#E9EEE9')
    for row in range(3):
        for col in range(3):
            x, y = 1593 + col * 132, 466 + row * 126
            if row == 0 and col == 1:
                paste_icon(x, y, 83)
                text(x-7, y+87, '牛马听书', 19, '#FFFFFF')
            else:
                draw.rounded_rectangle((x, y, x+83, y+83), radius=22, fill=['#355158', '#466268', '#607975'][(row+col)%3])
                draw.ellipse((x+27, y+27, x+56, y+56), outline='#87A09F', width=4)
    draw.rounded_rectangle((1692, 847, 1878, 853), radius=4, fill='#C0CFCA')
    text(1528, 911, '03  手机桌面示意', 29, bold=True)
    draw.line((100, 1080, 2100, 1080), fill='#DFE4DC', width=2)
    paste_icon(103, 1145, 120)
    text(261, 1130, '牛马听书', 46, bold=True)
    text(264, 1205, 'N M T S', 23, '#768279')
    text(829, 1142, '牛角与马耳', 27, bold=True)
    text(829, 1192, '呼应名字，留下一点牛马的幽默感', 23, '#768279')
    text(1470, 1142, '书页折线', 27, bold=True)
    text(1470, 1192, '在字母下方收成一本打开的书', 23, '#768279')
    text(103, 1314, '概念效果图 · 后续可继续细化线条、字距与小尺寸光学校正', 20, '#8A958D')
    output = Path(os.environ['RUNNER_TEMP']) / 'nmts-logo-d-preview.png'
    image.save(output)
    assert image.size == (2200, 1400)
    print('Rendered D logo preview: 2200 x 1400 PNG; source commit ' + os.environ['GITHUB_SHA'])


if __name__ == '__main__':
    main()

