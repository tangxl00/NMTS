"""Four silent launch motion studies. Execute on GitHub hosted runners only."""
import copy
import io
import math
import os
from functools import lru_cache
from pathlib import Path
from xml.etree import ElementTree as ET
import cairosvg
from PIL import Image, ImageDraw, ImageFont, ImageChops

W, H, FPS, FRAMES = 390, 780, 20, 76
ROOT = Path.cwd()
OUT = Path(os.environ['RUNNER_TEMP']) / 'nmts-visuals'
NAMES = [('a', '奶油翻书', '纸页展开 · 轻盈弹入'), ('b', '薄荷声波', '耳机落下 · 声波扩散'),
         ('c', '下班车窗', '城市后退 · 故事开始'), ('d', '月下故事', '星光汇聚 · 安静漂浮')]
NS = '{http://www.w3.org/2000/svg}'

def clamp(v): return max(0.0, min(1.0, v))
def ease(v): return 1 - (1 - clamp(v)) ** 3

@lru_cache(maxsize=None)
def font(size, bold=False):
    path = '/usr/share/fonts/opentype/noto/NotoSansCJK-' + ('Bold' if bold else 'Regular') + '.ttc'
    return ImageFont.truetype(path, size)

def label(canvas, xy, value, size=20, color='#49392F', bold=False, opacity=1, anchor='mm'):
    layer = Image.new('RGBA', canvas.size)
    ImageDraw.Draw(layer).text(xy, value, font=font(size, bold), fill=color, anchor=anchor)
    if opacity < 1:
        layer.putalpha(layer.getchannel('A').point(lambda a: round(a * clamp(opacity))))
    canvas.alpha_composite(layer)

@lru_cache(maxsize=None)
def mascot(part):
    svg = ET.fromstring((ROOT / 'docs/branding/nmts-cream.svg').read_bytes())
    group = svg.find(NS + 'g')
    selected = {'duo': range(2, 12), 'headset': [0, 1, 12, 13, 14],
                'book': [15, 16, 17], 'all': range(18)}[part]
    result = ET.Element(NS + 'svg', {'viewBox': '0 0 512 512', 'width': '512', 'height': '512'})
    target = ET.SubElement(result, NS + 'g', dict(group.attrib))
    for index in selected: target.append(copy.deepcopy(group[index]))
    return Image.open(io.BytesIO(cairosvg.svg2png(bytestring=ET.tostring(result)))).convert('RGBA')

def put(canvas, part, x=195, y=315, size=330, opacity=1, angle=0, squash=1):
    art = mascot(part).resize((max(1, round(size)), max(1, round(size * squash))), Image.Resampling.LANCZOS)
    if angle: art = art.rotate(angle, Image.Resampling.BICUBIC, expand=True)
    if opacity < 1: art.putalpha(art.getchannel('A').point(lambda a: round(a * clamp(opacity))))
    canvas.alpha_composite(art, (round(x - art.width / 2), round(y - art.height / 2)))

def bg(top, bottom):
    image = Image.new('RGBA', (W, H))
    draw = ImageDraw.Draw(image)
    rgb = lambda v: tuple(int(v[i:i+2], 16) for i in (1, 3, 5))
    a, b = rgb(top), rgb(bottom)
    for y in range(H):
        p = y / (H - 1)
        draw.line((0, y, W, y), fill=tuple(round(a[i] * (1-p) + b[i] * p) for i in range(3)) + (255,))
    return image

def star(draw, x, y, r, color):
    draw.polygon([(x, y-r), (x+r*.3, y-r*.3), (x+r, y), (x+r*.3, y+r*.3),
                  (x, y+r), (x-r*.3, y+r*.3), (x-r, y), (x-r*.3, y-r*.3)], fill=color)

def branding(im, t, color, muted, title_y=520, subtitle='忙完了，听一会儿'):
    enter = ease((t - .9) / .55)
    label(im, (195, title_y + 16 * (1-enter)), '牛马听书', 34, color, True, enter)
    label(im, (195, title_y+48), subtitle, 15, muted, opacity=ease((t-1.2)/.6))
    label(im, (195, 704), 'N M T S', 12, muted, opacity=ease((t-1.6)/.6))

def scene_a(t):
    im = bg('#FFF9ED', '#F4E8C9'); d = ImageDraw.Draw(im)
    enter = ease(t/.8)
    d.ellipse((53, 185, 337, 469), fill='#F2D987')
    d.ellipse((90, 429, 300, 450), fill='#E5D3AB')
    rise = ease((t-.22)/.72)
    put(im, 'duo', y=319+68*(1-rise), size=330, opacity=rise, angle=math.sin(t*4)*max(0,1-t/1.6)*3)
    put(im, 'headset', y=319-32*(1-rise), size=330, opacity=rise)
    put(im, 'book', y=319+12*(1-enter), size=330, opacity=enter, squash=.18+.82*enter)
    if .35 < t < 1.7:
        for n in range(3):
            p = clamp((t-.35-n*.11)/.7)
            x,y = 195+72*math.sin(p*math.pi),414-40*math.sin(p*math.pi)
            d.arc((x-45,y-24,x+45,y+24),195,340,fill='#FFF9E9',width=4)
    for n,(x,y) in enumerate([(78,233),(322,364),(297,180)]):
        star(d,x,y-4*math.sin(t*2+n),(3+n)*ease((t-.65-n*.12)/.35),'#9DAF88')
    branding(im,t,'#49392F','#89735B',subtitle='翻开故事，慢下来')
    return im

def scene_b(t):
    im=bg('#102D2C','#193D36'); d=ImageDraw.Draw(im)
    for n in range(4):
        p=(t*.34+n*.27)%1; r=90+165*p
        shade=tuple(round(a*(1-p)+b*p) for a,b in zip((74,127,106),(21,54,48)))
        d.ellipse((195-r,311-r,195+r,311+r),outline=shade,width=2)
    p=ease(t/.8)
    put(im,'duo',y=309+26*(1-p),size=310,opacity=p)
    put(im,'book',y=309,size=310,opacity=p)
    drop=ease((t-.32)/.75)
    put(im,'headset',y=309-155*(1-drop),size=310,opacity=drop)
    for n in range(21):
        x=95+n*10; wave=(.4+.6*math.sin(n*.72+t*5)**2)*ease((t-.7)/.6)
        height=max(1,(10+24*math.sin(n*.34)**2)*wave)
        d.rounded_rectangle((x,443-height/2,x+4,443+height/2),radius=2,fill='#9AD0B0')
    branding(im,t,'#FFF6E3','#A8C8B9',subtitle='戴上耳机，把喧闹调低')
    return im

def scene_c(t):
    im=bg('#FCEDD5','#F6D9B4'); d=ImageDraw.Draw(im)
    d.rounded_rectangle((39,151,351,465),radius=112,fill='#C78F6B')
    d.rounded_rectangle((48,160,342,453),radius=103,fill='#FFDBB0')
    window=Image.new('RGBA',(278,270)); wd=ImageDraw.Draw(window)
    for y in range(270): wd.line((0,y,278,y),fill=(250-round(y*.12),185+round(y*.12),137+round(y*.16),255))
    wd.ellipse((168,28,222,82),fill='#FFF1BC')
    for band in range(2):
        for n in range(9):
            x=(n*51-t*(17+band*16))%459-70; roof=112+((n*37+band*25)%65)+band*22
            wd.rounded_rectangle((x,roof,x+40,285),radius=3,fill=['#DA9C79','#BA8470'][band])
            for wy in range(roof+12,254,18):
                wd.rectangle((x+9,wy,x+13,wy+5),fill='#F6CF9E')
                wd.rectangle((x+25,wy,x+29,wy+5),fill='#F6CF9E')
    mask=Image.new('L',window.size); ImageDraw.Draw(mask).rounded_rectangle((0,0,277,269),radius=91,fill=255)
    im.paste(window,(56,169),mask)
    arrival=ease(t/.95)
    put(im,'all',x=195+150*(1-arrival),y=340+math.sin(t*3)*1.5,size=310,opacity=arrival)
    ImageDraw.Draw(im).rounded_rectangle((45,443,345,472),radius=13,fill='#A46B4F')
    label(im,(195,120),'今 日 已 下 班',12,'#9B6F55',opacity=ease((t-.1)/.5))
    branding(im,t,'#51392D','#966D53',title_y=530,subtitle='把路途，留给好故事')
    return im

def scene_d(t):
    im=bg('#1D2448','#35304F'); d=ImageDraw.Draw(im)
    for n in range(24):
        x=24+(n*73)%342; y=100+(n*97)%395; strength=.45+.55*math.sin(t*1.4+n)**2
        color=tuple(round(c*strength) for c in (211,209,224)); r=1.4 if n%4 else 2.4
        d.ellipse((x-r,y-r,x+r,y+r),fill=color)
    p=ease(t/1.05); moon_y=365+8*math.sin(t*1.7)
    d.ellipse((57,moon_y-40,333,moon_y+83),fill='#A49AB8')
    d.ellipse((58,moon_y-43,332,moon_y+59),fill='#E8DEC8')
    d.arc((29,244,361,436),12,168,fill='#8A83A4',width=2)
    put(im,'all',y=293+48*(1-p)+8*math.sin(t*1.7),size=295,opacity=p,angle=2*math.sin(t*1.4))
    angle=-2.4+t*.45
    star(d,195+167*math.cos(angle),340+92*math.sin(angle),7,'#F6D995')
    branding(im,t,'#F8F0DE','#BDB5CE',title_y=536,subtitle='今晚，也有故事陪你')
    return im

SCENES=[scene_a,scene_b,scene_c,scene_d]

def chrome(im,dark=False):
    d=ImageDraw.Draw(im); color='#F7F1E6' if dark else '#564339'
    label(im,(27,31),'9:41',12,color,True,anchor='lm')
    d.rounded_rectangle((148,17,242,43),radius=13,fill='#161918')
    for n in range(4): d.rectangle((324+n*5,32-n*2,326+n*5,37),fill=color)
    d.rounded_rectangle((351,26,375,37),radius=3,outline=color,width=1)
    d.rounded_rectangle((354,29,371,34),radius=1,fill=color)
    d.rounded_rectangle((143,758,247,762),radius=2,fill=color)
    return im

def frame(which,t): return chrome(SCENES[which](min(t,3.15)),which in (1,3)).convert('RGB')

def overview(panels):
    im=Image.new('RGBA',(1320,890),'#F3F1EB')
    label(im,(55,58),'牛马听书 / 开屏动效四案',34,'#2D3932',True,anchor='lm')
    label(im,(57,104),'同一组角色，四种进入故事的方式',17,'#758077',anchor='lm')
    d=ImageDraw.Draw(im)
    for n,panel in enumerate(panels):
        x=49+n*318; d.rounded_rectangle((x-6,153,x+277,713),radius=39,fill='#252C28')
        art=panel.resize((271,542),Image.Resampling.LANCZOS).convert('RGBA')
        mask=Image.new('L',art.size); ImageDraw.Draw(mask).rounded_rectangle((0,0,270,541),radius=33,fill=255)
        im.paste(art,(x,162),mask)
        key,name,caption=NAMES[n]
        label(im,(x+135,760),key.upper()+'  '+name,25,'#34453A',True)
        label(im,(x+135,805),caption,16,'#768278')
    label(im,(57,854),'静音概念预览 · 循环用于对比 · 正式开屏按加载完成提前结束',15,'#8B9289',anchor='lm')
    return im.convert('RGB')

def main():
    if os.environ.get('GITHUB_ACTIONS')!='true' or os.environ.get('RUNNER_ENVIRONMENT')!='github-hosted':
        raise SystemExit('Render only on GitHub hosted runners.')
    OUT.mkdir(parents=True,exist_ok=True); all_frames=[]
    for n,(key,name,_) in enumerate(NAMES):
        frames=[frame(n,k/FPS) for k in range(FRAMES)]
        assert ImageChops.difference(frames[6],frames[42]).getbbox(), 'Animation must change visibly'
        frames[0].save(OUT/f'splash-{key}.gif',save_all=True,append_images=frames[1:],duration=50,loop=0,optimize=True)
        frames[52].save(OUT/f'splash-{key}-still.png'); all_frames.append(frames)
        with Image.open(OUT/f'splash-{key}.gif') as gif: assert gif.n_frames>=50 and gif.size==(W,H)
        print(f'{key.upper()} {name}: {len(frames)} silent frames, {W}x{H}')
    compare=[overview([all_frames[n][k] for n in range(4)]) for k in range(FRAMES)]
    compare[0].save(OUT/'splash-four.gif',save_all=True,append_images=compare[1:],duration=50,loop=0,optimize=True)
    compare[52].save(OUT/'splash-four-still.png')
    assert all(file.stat().st_size<15_000_000 for file in OUT.iterdir())
    print('Rendered four motion concepts and comparison on source '+os.environ['GITHUB_SHA'])

if __name__=='__main__': main()
