"""Stand-in alternate app icons derived from the default AppIcon.icon: the same symbol on other fills.
They are sold in the learning-mode shop (`LabAppIcon`); replace them with drawn artwork by editing the
Icon Composer documents and Android drawables, keeping their names.

iOS: Icon Composer documents next to AppIcon.icon. Android: adaptive-icon backgrounds/foreground vectors plus legacy PNGs.
Run from anywhere: python3 native-ios/scripts/make_alternate_icons.py <repository root>
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

root = sys.argv[1]
ios = os.path.join(root, 'native-ios')
res = os.path.join(root, 'flutter/android/app/src/main/res')
svg = open(os.path.join(ios, 'AppIcon.icon/Assets/symbol.svg')).read()
paths = re.findall(r'<path d="([^"]+)"', svg)

# name: (top colour, bottom colour, symbol colour). The default is white over light grey with a black symbol.
VARIANTS = {
    'Midnight': ('2A2F3D', '07080C', 'FFFFFF'),
    'Gold': ('FFD36B', 'E08A00', '2A1A06'),
    'Violet': ('9A84FF', '5B3FD9', 'FFFFFF'),
}


def hx(h):
    return 'srgb:%.5f,%.5f,%.5f,1.00000' % tuple(int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))


base = json.load(open(os.path.join(ios, 'AppIcon.icon/icon.json')))
for name, (top, bottom, ink) in VARIANTS.items():
    d = json.loads(json.dumps(base))
    # The default's gradient runs from its first colour at the foot (y 1) to its second at the top (y 0).
    d['fill'] = {'linear-gradient': [hx(bottom), hx(top)], 'orientation': base['fill']['orientation']}
    layer = d['groups'][0]['layers'][0]
    layer['fill'] = {'solid': hx(ink)}
    layer['fill-specializations'] = [{'appearance': 'tinted', 'value': {'solid': 'extended-gray:1.00000,1.00000'}}]
    folder = os.path.join(ios, f'AppIcon-{name}.icon')
    os.makedirs(os.path.join(folder, 'Assets'), exist_ok=True)
    shutil.copy(os.path.join(ios, 'AppIcon.icon/Assets/symbol.svg'), os.path.join(folder, 'Assets/symbol.svg'))
    with open(os.path.join(folder, 'icon.json'), 'w') as out:
        json.dump(d, out, indent=2)
        out.write('\n')

# Android: one foreground vector per symbol colour (the 1024 square inset as the default's is), a gradient background,
# and a monochrome layer for themed icons; PNGs for launchers before adaptive icons (API < 26).
os.makedirs(os.path.join(res, 'drawable'), exist_ok=True)
os.makedirs(os.path.join(res, 'mipmap-anydpi-v26'), exist_ok=True)


def vector(color):
    body = ''.join(f'    <path android:fillColor="#{color}" android:pathData="{p}" />\n' for p in paths)
    return ('<?xml version="1.0" encoding="utf-8"?>\n'
            '<!-- The TEGNAL symbol of the default icon, drawn as a vector (stand-in alternate icons, tool: make_icons.py). -->\n'
            '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
            '    android:width="108dp" android:height="108dp"\n'
            '    android:viewportWidth="1024" android:viewportHeight="1024">\n'
            f'{body}</vector>\n')


inset = ('<?xml version="1.0" encoding="utf-8"?>\n'
         '<!-- Placed in the 72dp viewport the launcher shows, as tegnal_launcher_inset places the default symbol. -->\n'
         '<inset xmlns:android="http://schemas.android.com/apk/res/android"\n'
         '    android:drawable="@drawable/{src}"\n'
         '    android:insetLeft="16.6667%" android:insetTop="16.6667%"\n'
         '    android:insetRight="16.6667%" android:insetBottom="16.6667%" />\n')

for name, (top, bottom, ink) in VARIANTS.items():
    key = name.lower()
    with open(os.path.join(res, f'drawable/tegnal_icon_{key}_symbol.xml'), 'w') as out:
        out.write(vector(ink))
    with open(os.path.join(res, f'drawable/tegnal_icon_{key}_foreground.xml'), 'w') as out:
        out.write(inset.replace('{src}', f'tegnal_icon_{key}_symbol'))
    with open(os.path.join(res, f'drawable/tegnal_icon_{key}_background.xml'), 'w') as out:
        out.write('<?xml version="1.0" encoding="utf-8"?>\n'
                  '<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">\n'
                  f'    <gradient android:angle="270" android:startColor="#{top}" android:endColor="#{bottom}" />\n'
                  '</shape>\n')
    with open(os.path.join(res, f'mipmap-anydpi-v26/ic_launcher_{key}.xml'), 'w') as out:
        out.write('<?xml version="1.0" encoding="utf-8"?>\n'
                  '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
                  f'    <background android:drawable="@drawable/tegnal_icon_{key}_background" />\n'
                  f'    <foreground android:drawable="@drawable/tegnal_icon_{key}_foreground" />\n'
                  '    <monochrome android:drawable="@drawable/tegnal_icon_mono_foreground" />\n'
                  '</adaptive-icon>\n')
    # Legacy square PNGs: the gradient with the symbol at the size the default's PNGs use.
    full = ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">'
            f'<defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#{top}"/>'
            f'<stop offset="1" stop-color="#{bottom}"/></linearGradient></defs>'
            '<rect width="1024" height="1024" fill="url(#g)"/>'
            + ''.join(f'<path fill="#{ink}" d="{p}"/>' for p in paths) + '</svg>')
    tmp = os.path.join(tempfile.gettempdir(), f'tegnal-icon-{key}.svg')
    with open(tmp, 'w') as out:
        out.write(full)
    for folder, size in [('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)]:
        subprocess.run(['rsvg-convert', '-w', str(size), '-h', str(size), '-o',
                        os.path.join(res, f'mipmap-{folder}/ic_launcher_{key}.png'), tmp], check=True)
    # A large preview for checking by eye (not shipped).
    subprocess.run(['rsvg-convert', '-w', '512', '-h', '512', '-o', tmp.replace('.svg', '.png'), tmp], check=True)

# The themed-icon layer: the symbol in one colour (Android tints it).
with open(os.path.join(res, 'drawable/tegnal_icon_mono_symbol.xml'), 'w') as out:
    out.write(vector('000000'))
with open(os.path.join(res, 'drawable/tegnal_icon_mono_foreground.xml'), 'w') as out:
    out.write(inset.replace('{src}', 'tegnal_icon_mono_symbol'))
print('ok')
