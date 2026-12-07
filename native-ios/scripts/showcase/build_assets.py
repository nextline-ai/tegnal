#!/usr/bin/env python3
"""Builds the showcase image library from the user's original pictures (never committed, never bundled into the app).

Reads <originals>/asset-manifest.json (53 pictures in twelve folders) and writes <out>/ with the pictures under plain names,
plus library.json / library-<lang>.json: image-mode backups whose addresses are https://showcase.invalid/<file>.

Comics and video come from <sources> (user_data/marketing/source-assets, made for the showcase: original covers, one
Japanese work's pages, video start frames and one clip) and go to catalog-<lang>.json: the works and videos the app's
fixture sources show in comics and video mode (Showcase.swift). Nothing in them names a real website.
"""
from pathlib import Path
import argparse, datetime, hashlib, json, shutil, subprocess

here = Path(__file__).resolve().parent
# user_data lives in the main checkout, also when this runs from a worktree.
repo = Path(subprocess.check_output(['git', 'rev-parse', '--path-format=absolute', '--git-common-dir'], cwd=here, text=True).strip()).parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--originals', type=Path, default=repo / 'user_data' / 'marketing' / 'generated')
parser.add_argument('--sources', type=Path, default=repo / 'user_data' / 'marketing' / 'source-assets')
parser.add_argument('--out', type=Path, default=repo / 'user_data' / 'marketing' / 'showcase' / 'assets')
args = parser.parse_args()

manifest = json.loads((args.originals / 'asset-manifest.json').read_text())
for item in manifest:
    digest = hashlib.sha256((args.originals / item['file']).read_bytes()).hexdigest()
    assert digest == item['sha256'], ('original changed', item['file'])

# Folder names in each language; the first is the library's uncategorized folder.
names = {
    '미분류': {'ko': '', 'en': '', 'ja': ''},
    '풍경': {'ko': '풍경', 'en': 'Landscapes', 'ja': '風景'},
    '공간': {'ko': '공간', 'en': 'Spaces', 'ja': '空間'},
    '식물': {'ko': '식물', 'en': 'Plants', 'ja': '植物'},
    '계절': {'ko': '계절', 'en': 'Seasons', 'ja': '季節'},
    '여행의 순간': {'ko': '여행의 순간', 'en': 'Travel moments', 'ja': '旅のひととき'},
    # Added later, so the iPad's wider Saved grid fills up.
    '바다': {'ko': '바다', 'en': 'Sea', 'ja': '海'},
    '카페': {'ko': '카페', 'en': 'Cafés', 'ja': 'カフェ'},
    '꽃': {'ko': '꽃', 'en': 'Flowers', 'ja': '花'},
    '하늘': {'ko': '하늘', 'en': 'Sky', 'ja': '空'},
    '골목': {'ko': '골목', 'en': 'Alleys', 'ja': '路地'},
    '빛과 그림자': {'ko': '빛과 그림자', 'en': 'Light & shadow', 'ja': '光と影'},
}
order = list(names)
ids = {name: 'unsorted' if name == '미분류' else next(m['folder_id'] for m in manifest if m['folder_name'] == name) for name in order}
# Uncategorized's colour, then the palette a new image library gives its folders.
colors = [0xFF00C853, 0xFF1F6BFF, 0xFFFF3B30, 0xFFFF9500, 0xFF8E4BFF, 0xFFFF2D87,
          0xFF00C7BE, 0xFFA2845E, 0xFFFFCC00, 0xFF5AC8FA, 0xFF5856D6, 0xFF34C759]
tags = {'미분류': ['still_life', 'sunlight'], '풍경': ['scenery', 'sky'], '공간': ['indoors', 'plants'], '식물': ['nature', 'plants'],
        '계절': ['nature', 'scenery'], '여행의 순간': ['travel', 'scenery'], '바다': ['ocean', 'scenery'], '카페': ['coffee', 'indoors'],
        '꽃': ['flowers', 'nature'], '하늘': ['sky', 'clouds'], '골목': ['street', 'travel'], '빛과 그림자': ['shadow', 'sunlight']}
# Interleaved, so the feed mixes colours and subjects. The first 24 keep their post ids (scenes open post 1004 and so on);
# the pictures added later follow them, saved earlier, so they fill the lower part of Saved.
groups = {name: [m for m in manifest if m['folder_name'] == name] for name in order}
def interleave(lists):
    return [items[i] for i in range(max(map(len, lists))) for items in lists if i < len(items)]
first = order[:6]
pictures = interleave([groups[name][:4] for name in first]) + interleave([groups[name][4:] if name in first else groups[name] for name in order])

out = args.out.resolve()
out.mkdir(parents=True, exist_ok=True)
server = dict(id='showcase', name='Images', baseURL='https://showcase.invalid', engine='danbooru')
now = datetime.datetime.now(datetime.timezone.utc).timestamp()
favorites = []
for index, item in enumerate(pictures):
    post_id = 1001 + index
    filename = f'showcase-{post_id}.png'
    shutil.copy2(args.originals / item['file'], out / filename)
    url = f'https://showcase.invalid/{filename}'
    post = dict(serverID=server['id'], postID=post_id, previewURL=url, sampleURL=url, fileURL=url, width=item['width'], height=item['height'],
                tags=tags[item['folder_name']], artists=[], rating='g', score=0, fileExtension='png', poolIDs=[])
    favorites.append(dict(post=post, folderID=ids[item['folder_name']], savedAt=now - index))
queries = ['scenery sky', 'nature plants', 'indoors plants', 'travel scenery']
for language in ['ko', 'en', 'ja']:
    folders = [dict(id=ids[name], name=names[name][language], color=colors[i]) for i, name in enumerate(order)]
    backup = dict(format='tegnal-image-library', version=1, exportedAt=now - 978307200, servers=[server], folders=folders, favorites=favorites,
                  history=[dict(serverID=server['id'], query=q, usedAt=now - i) for i, q in enumerate(queries)],
                  savedTags=[dict(serverID=server['id'], name=q, kind='search') for q in queries]
                  + [dict(serverID=server['id'], name=t, kind='tag') for t in ['scenery', 'plants', 'nature', 'sky', 'indoors']],
                  blacklist={server['id']: ''}, selectedServerIDs=[server['id']])
    (out / f'library-{language}.json').write_text(json.dumps(backup, ensure_ascii=False, indent=1) + '\n')
shutil.copy2(out / 'library-en.json', out / 'library.json')

# Comics: three made-up artists with runs (folded into one row each in Explore) and three works on their own.
# Titles are Japanese, as the works are; the feed's title translation shows them in the reader's language.
covers = args.sources / 'comics' / 'covers'
pages = args.sources / 'comics' / 'pages'
works = [  # (cover, title, artist, tags) in feed order
    ('11', '雨上がりの郵便局', '柚木さら', ['tag:slice of life', 'tag:full color']),
    ('09', '深夜パン工房', '宮葉ナギ', ['tag:comedy', 'tag:cooking']),
    ('01', 'しおかぜ喫茶の朝 1', '灯野こより', ['tag:slice of life', 'tag:cafe', 'tag:comedy']),
    ('02', 'しおかぜ喫茶の朝 2', '灯野こより', ['tag:slice of life', 'tag:cafe']),
    ('03', 'しおかぜ喫茶の朝 3', '灯野こより', ['tag:slice of life', 'tag:cafe']),
    ('04', '灯台守のレシピ帳', '灯野こより', ['tag:cooking', 'tag:slice of life']),
    ('12', 'ロボットと庭師', '森崎アオ', ['tag:science fiction', 'tag:slice of life']),
    ('05', '星図の旅人 1', '鷺坂トオル', ['tag:fantasy', 'tag:adventure']),
    ('06', '星図の旅人 2', '鷺坂トオル', ['tag:fantasy', 'tag:adventure']),
    ('07', '星図の旅人 3', '鷺坂トオル', ['tag:fantasy', 'tag:adventure']),
    ('08', '錬金術師と雪の街', '鷺坂トオル', ['tag:fantasy']),
    ('10', '猫と古書店', '宮葉ナギ', ['tag:slice of life', 'tag:cats']),
]


def png_size(path):
    head = path.read_bytes()[16:24]
    return int.from_bytes(head[:4], 'big'), int.from_bytes(head[4:], 'big')


comics = []
for index, (cover, title, artist, work_tags) in enumerate(works):
    work_id = 990000001 + index
    files = [covers / f'{cover}.png'] + ([pages / f'p{n}.png' for n in range(1, 7)] if cover == '01' else [])
    entries = []
    for number, source in enumerate(files, 1):
        name = f'comics-{work_id}-{number}.png'
        shutil.copy2(source, out / name)
        width, height = png_size(source)
        entries.append(dict(file=name, width=width, height=height))
    comics.append(dict(id=work_id, title=title, artists=[artist], tags=work_tags, pages=entries))

# Video: start frames as thumbnails in three channels; the clip made from v08 plays for every video.
frames = args.sources / 'video'
shutil.copy2(frames / 'v08.mov', out / 'video-clip.mov')
channels = [dict(slug='quiet-travels', name=dict(ko='조용한 여행', en='Quiet Travels', ja='しずかな旅'), subscribers='128K'),
            dict(slug='kitchen-hours', name=dict(ko='부엌의 시간', en='Kitchen Hours', ja='台所の時間'), subscribers='342K'),
            dict(slug='handmade-days', name=dict(ko='손으로 만드는 날', en='Handmade Days', ja='手しごと日和'), subscribers='86K')]
videos = [  # (frame, channel, duration, ko, en, ja)
    ('v08', 1, '16:30', '모닥불로 만드는 아침밥', 'Campfire breakfast', '焚き火で作る朝ごはん'),
    ('v01', 0, '12:48', '첫 배 타고 섬으로', 'Taking the first ferry to the island', '朝いちばんのフェリーで島へ'),
    ('v09', 2, '19:44', '물레로 찻잔 만들기', 'Throwing a teacup on the wheel', 'ろくろで湯のみを作る'),
    ('v05', 1, '14:22', '처음 만드는 시골빵', 'My first country loaf', 'はじめての田舎パン'),
    ('v02', 0, '18:05', '고요한 호수 카약 한 바퀴', 'Kayaking around a quiet lake', '静かな湖をカヤックで一周'),
    ('v12', 2, '2:00:00', '비 오는 카페 작업용 BGM', 'Rainy café ambience for work', '雨のカフェ 作業用BGM'),
    ('v06', 1, '21:40', '하룻밤 걸려 만드는 닭 백탕 라멘', 'Overnight chicken paitan ramen', '一晩かけて作る鶏白湯ラーメン'),
    ('v04', 0, '25:11', '단풍 숲길 걷기 4K', 'Autumn forest walk 4K', '紅葉の森を歩く 4K'),
    ('v10', 2, '1:00:00', '비 오는 날의 피아노 1시간', 'One hour of rainy-day piano', '雨の日のピアノ 1時間'),
    ('v07', 1, '9:58', '딸기 쇼트케이크', 'Strawberry shortcake', 'いちごのショートケーキ'),
    ('v03', 0, '1:02:30', '야간열차 창밖 풍경', 'From the night-train window', '夜行列車の車窓から'),
    ('v11', 2, '11:16', '만년필로 거리 스케치', 'Sketching the town with a fountain pen', '万年筆で街をスケッチ'),
]
for frame, *_ in videos:
    shutil.copy2(frames / f'{frame}.png', out / f'video-{frame}.png')
added = {'ko': '{}일 전', 'en': '{} days ago', 'ja': '{}日前'}
for language in ['ko', 'en', 'ja']:
    entries = []
    for index, (frame, channel, duration, *titles) in enumerate(videos):
        seconds = sum(int(part) * 60 ** power for power, part in enumerate(reversed(duration.split(':'))))
        entries.append(dict(key=f'showcase-{frame}', title=dict(zip(['ko', 'en', 'ja'], titles))[language], thumbnail=f'video-{frame}.png',
                            clip='video-clip.mov', duration=seconds, views=18_400 + index * 73_500, rating=92 + index % 7,
                            channel=dict(slug=channels[channel]['slug'], name=channels[channel]['name'][language], subscribers=channels[channel]['subscribers']),
                            added=added[language].format(index % 9 + 1)))
    # The work's lines in this language, by their Japanese text: what AI translation shows in a showcase scene.
    lines = args.sources / 'comics' / f'translations-{language}.json'
    translations = json.loads(lines.read_text()) if lines.exists() else None
    (out / f'catalog-{language}.json').write_text(json.dumps(dict(comics=comics, videos=entries, translations=translations),
                                                             ensure_ascii=False, indent=1) + '\n')

# The comic text models compiled for the simulator, laid out as a download installs them (Showcase.installComicTextModels).
models = repo / 'docs' / 'ocr' / 'model' / 'publish' / 'comic-text'
if (models / 'listing.json').exists():
    listing = json.loads((models / 'listing.json').read_text())
    folder = out / 'comic-text'
    folder.mkdir(exist_ok=True)
    for package in ['detector', 'ocr-encoder', 'ocr-decoder']:
        compiled = folder / f"{package}-v{listing['version']}.mlmodelc"
        if not compiled.exists():
            subprocess.run(['xcrun', 'coremlcompiler', 'compile', str(models / f'{package}.mlpackage'), str(folder)], check=True,
                           stdout=subprocess.DEVNULL)
            (folder / f'{package}.mlmodelc').rename(compiled)
    shutil.copy2(models / 'vocab.txt', folder / 'vocab.txt')
    (folder / 'installed.json').write_text(json.dumps(dict(listing, files=[]), ensure_ascii=False) + '\n')
print(json.dumps(dict(assets=str(out), pictures=len(pictures), comics=len(comics), videos=len(videos)), ensure_ascii=False))
