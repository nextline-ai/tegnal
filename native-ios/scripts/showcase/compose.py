#!/usr/bin/env python3
"""Turns raw showcase captures into store screenshots, website images and social posts (templates/post.html, headless Chrome).

    python3 native-ios/scripts/showcase/compose.py                       # every format from every capture there is
    python3 native-ios/scripts/showcase/compose.py --formats store,square --variants ko-dark

Formats (pixels):
  store       App Store, from the device's raw size: iPhone 1320×2868 (6.9"), iPad 2064×2752 (13"). Scenes with a "store" number.
  web         the device alone on a transparent background, 900 px wide device, for the website. Scenes with a "web" page.
  square      1080×1080, portrait 1080×1350, story 1080×1920, wide 1600×900: social posts. Scenes marked "social".
Output: user_data/marketing/showcase/out/<format>/<device>/<language>-<theme>/<name>.png, with index.html to look them over.
"""
from pathlib import Path
import argparse, html, json, struct, subprocess, sys, tempfile

here = Path(__file__).resolve().parent
repo = Path(subprocess.check_output(['git', 'rev-parse', '--path-format=absolute', '--git-common-dir'], cwd=here, text=True).strip()).parent
root = repo / 'user_data' / 'marketing' / 'showcase'
chrome = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'

SIZES = {'square': (1080, 1080), 'portrait': (1080, 1350), 'story': (1080, 1920), 'wide': (1600, 900)}
STORE = {'iphone': (1320, 2868), 'ipad': (2064, 2752)}
AREAS = {
    'home': (('TEGNAL', 'TEGNAL', 'TEGNAL'), '#7C5CFF', '#FF7A59'),
    'learning': (('학습 모드', 'Learning mode', '学習モード'), '#8E4BFF', '#1F6BFF'),
    'image': (('이미지 모드', 'Image mode', '画像モード'), '#1F6BFF', '#00C2A8'),
    'comics': (('만화 모드', 'Comics mode', 'マンガモード'), '#FF9500', '#FF2D87'),
    'video': (('동영상 모드', 'Video mode', '動画モード'), '#FF3B30', '#FF9500'),
    'shared': (('TEGNAL', 'TEGNAL', 'TEGNAL'), '#00C853', '#1F6BFF'),
}
THEMES = {'dark': dict(bg='#0c0c11', ink='#ffffff', sub='#a9a9b6'), 'light': dict(bg='#f5f5f8', ink='#111116', sub='#5b5b68')}

parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument('--formats', default='store,web,square,portrait,story,wide')
parser.add_argument('--devices', default='iphone,ipad')
parser.add_argument('--variants', help='e.g. ko-dark,en-light; all captured by default')
parser.add_argument('--scenes', help='Comma-separated scene ids')
args = parser.parse_args()


def png_size(path):
    with open(path, 'rb') as file:
        header = file.read(24)
    return struct.unpack('>II', header[16:24])


def geometry(layout, width, height, aspect, ipad):
    """Device width in px and its top edge, for a capture of height/width = aspect."""
    if layout == 'store': return width * (.80 if ipad else .78), '24%'
    if layout == 'square': return width * (.58 if ipad else .56), '34%'
    if layout == 'portrait': return width * (.64 if ipad else .62), '31%'
    if layout == 'story': return width * (.76 if ipad else .72), '25%'
    if layout == 'wide': return min(width * .38, height * 1.25 / aspect), '12%'
    return 900, '50%'


template = (here / 'templates' / 'post.html').read_text()
catalog = {s['id']: s for s in json.loads((here / 'scenes.json').read_text())['scenes']}
wanted_scenes = set(args.scenes.split(',')) if args.scenes else None
wanted_variants = set(args.variants.split(',')) if args.variants else None
formats = args.formats.split(',')
work = Path(tempfile.mkdtemp(prefix='showcase-compose-'))
made = []
for device in args.devices.split(','):
    for folder in sorted((root / 'raw' / device).glob('*-*')):
        variant = folder.name
        if wanted_variants and variant not in wanted_variants: continue
        language, theme = variant.split('-')
        index = ['ko', 'en', 'ja'].index(language)
        for raw in sorted(folder.glob('*.png')):
            scene = catalog.get(raw.stem)
            if not scene or (wanted_scenes and scene['id'] not in wanted_scenes): continue
            title, body = scene['caption'][language]
            names, accent, accent2 = AREAS[scene['area']]
            w, h = png_size(raw)
            aspect = h / w
            ipad = device == 'ipad'
            for fmt in formats:
                if fmt == 'store' and 'store' not in scene: continue
                if fmt == 'web' and 'web' not in scene: continue
                if fmt in SIZES and not scene.get('social'): continue
                if fmt == 'store': width, height = STORE[device]
                elif fmt == 'web':
                    inner = 900 * (1 - .044)
                    width, height = 940, round(inner * aspect + 900 * .044 + 40)
                else: width, height = SIZES[fmt]
                layout = fmt if fmt in ('store', 'web', 'wide', 'story', 'square', 'portrait') else 'store'
                device_width, top = geometry(layout, width, height, aspect, ipad)
                font = {'store': width * .072, 'square': 64, 'portrait': 68, 'story': 78, 'wide': 66}.get(layout, 60)
                page = template.format(lang=language, layout=layout, width=width, height=height, device_width=round(device_width), device_top=top,
                                       font=round(font), radius=.075 if ipad else .135, screen_radius=.055 if ipad else .115,
                                       accent=accent, accent2=accent2, eyebrow=html.escape(names[index]), title=html.escape(title),
                                       body=html.escape(body), image=raw.resolve().as_uri(), **THEMES[theme])
                name = (f"{scene['store']:02d}-" if fmt == 'store' else '') + scene['id']
                target = root / 'out' / fmt / device / variant / f'{name}.png'
                target.parent.mkdir(parents=True, exist_ok=True)
                source = work / f'{fmt}-{device}-{variant}-{scene["id"]}.html'
                source.write_text(page)
                subprocess.run([chrome, '--headless=new', '--disable-gpu', '--hide-scrollbars', '--force-device-scale-factor=1',
                                '--allow-file-access-from-files', '--default-background-color=00000000', f'--window-size={width},{height}',
                                f'--screenshot={target}', source.as_uri()], check=True, capture_output=True)
                assert png_size(target) == (width, height), (target, png_size(target))
                made.append(target)
                print(target.relative_to(root), flush=True)

# A page to look everything over.
rows = ''.join(f'<figure><img src="{p.relative_to(root / "out")}" loading="lazy"><figcaption>{p.relative_to(root / "out")}</figcaption></figure>'
               for p in sorted((root / 'out').rglob('*.png')))
(root / 'out' / 'index.html').write_text('<!DOCTYPE html><meta charset="utf-8"><title>Showcase</title><style>body{font:13px -apple-system;background:#777;'
                                         'display:flex;flex-wrap:wrap;gap:16px;padding:16px}figure{margin:0;width:260px}img{width:100%;background:'
                                         'repeating-conic-gradient(#999 0 25%,#bbb 0 50%) 0/16px 16px}</style>' + rows)
print(f'{len(made)} images; overview: {root / "out" / "index.html"}')
