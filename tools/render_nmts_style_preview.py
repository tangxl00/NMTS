"""Logo concept sheet; execution and image output stay on GitHub hosted runners."""
import io
import os
from pathlib import Path
import cairosvg
from PIL import Image, ImageDraw, ImageFont


def main():
    if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
        raise SystemExit('Render only on GitHub hosted runners.')
    root = Path(__file__).resolve().parents[1]
    canvas = Image.new('RGB', (2400, 1460), '#F7F5EF')
    pen = ImageDraw.Draw(canvas)
    regular = '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc'
    bold = '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc'
    def text(x, y, label, size, color='#343C35', heavy=False):
        pen.text((x, y), label, font=ImageFont.truetype(bold if heavy else regular, size), fill=color)
    text(80, 63, '牛马听书', 64, heavy=True)
    text(84, 158, '三种新的角色风格', 29, '#81897C')
    text(1925, 117, 'STYLE EXPLORATION / 02', 21, '#81897C')
    options = [
        ('nmts-cream.svg', '01  奶油贴纸', '温暖、松弛，像陪你下班的搭子', '#FFFCF4', '#49392F'),
        ('nmts-mono.svg', '02  黑白粗线', '轮廓鲜明，带一点独立电台气质', '#FFFFFF', '#1D211E'),
        ('nmts-pop.svg', '03  亮色扁平', '明亮、轻快，更偏年轻的应用图标', '#F9F7FF', '#5849B5'),
    ]
    for index, (filename, title, caption, paper, ink) in enumerate(options):
        x = 80 + index * 760
        pen.rounded_rectangle((x, 250, x+720, 1350), radius=38, fill=paper, outline='#E3E6DD', width=2)
        text(x+48, 282, title, 28, ink, True)
        svg = (root / 'docs/branding' / filename).read_bytes()
        def paste_icon(left, top, size):
            art = Image.open(io.BytesIO(cairosvg.svg2png(bytestring=svg, output_width=size, output_height=size))).convert('RGBA')
            canvas.paste(art, (left, top), art)
        paste_icon(x+85, 365, 550)
        word = '牛马听书'
        word_font = ImageFont.truetype(bold, 50)
        width = pen.textbbox((0, 0), word, font=word_font)[2]
        pen.text((x+(720-width)//2, 954), word, font=word_font, fill=ink)
        text(x+77, 1038, caption, 25, '#7D877D')
        pen.line((x+48, 1115, x+672, 1115), fill='#E7E8DF', width=2)
        text(x+48, 1150, '桌面小图标', 20, '#8C9388')
        paste_icon(x+270, 1151, 84)
        paste_icon(x+403, 1167, 60)
        paste_icon(x+524, 1179, 36)
        text(x+285, 1256, '大', 18, '#8C9388')
        text(x+424, 1256, '中', 18, '#8C9388')
        text(x+536, 1256, '小', 18, '#8C9388')
    text(84, 1394, '牛 × 马 × 耳机 × 书页       /       先比较图形与气质，再细化最终标识', 23, '#81897C')
    output = Path(os.environ['RUNNER_TEMP']) / 'nmts-logo-styles-v2.png'
    canvas.save(output)
    assert canvas.size == (2400, 1460)
    print('Rendered three new styles: 2400 x 1460 PNG; source commit ' + os.environ['GITHUB_SHA'])


if __name__ == '__main__':
    main()

