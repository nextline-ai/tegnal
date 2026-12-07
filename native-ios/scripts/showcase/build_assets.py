#!/usr/bin/env python3
"""Builds the showcase image library from the user's original pictures (never committed, never bundled into the app).

Reads <originals>/asset-manifest.json (24 pictures in six folders) and writes <out>/ with the pictures under plain names,
plus library.json / library-<lang>.json: image-mode backups whose addresses are https://showcase.invalid/<file>.
"""
from pathlib import Path
import argparse, datetime, hashlib, json, shutil, subprocess

here = Path(__file__).resolve().parent
# user_data lives in the main checkout, also when this runs from a worktree.
repo = Path(subprocess.check_output(['git', 'rev-parse', '--path-format=absolute', '--git-common-dir'], cwd=here, text=True).strip()).parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--originals', type=Path, default=repo / 'user_data' / 'marketing' / 'generated')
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
}
order = list(names)
ids = {name: 'unsorted' if name == '미분류' else next(m['folder_id'] for m in manifest if m['folder_name'] == name) for name in order}
# Uncategorized's colour, then the palette a new image library gives its folders.
colors = [0xFF00C853, 0xFF1F6BFF, 0xFFFF3B30, 0xFFFF9500, 0xFF8E4BFF, 0xFFFF2D87]
tags = {'미분류': ['still_life', 'sunlight'], '풍경': ['scenery', 'sky'], '공간': ['indoors', 'plants'], '식물': ['nature', 'plants'],
        '계절': ['nature', 'scenery'], '여행의 순간': ['travel', 'scenery']}
# Interleaved, so the feed mixes colours and subjects.
groups = {name: [m for m in manifest if m['folder_name'] == name] for name in order}
pictures = [groups[name][i] for i in range(4) for name in order if i < len(groups[name])]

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
print(json.dumps(dict(assets=str(out), pictures=len(pictures)), ensure_ascii=False))
