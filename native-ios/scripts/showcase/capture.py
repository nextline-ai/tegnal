#!/usr/bin/env python3
"""Captures showcase scenes from the Debug app in the simulator (ShowcaseUITests), in each language and theme.

    python3 native-ios/scripts/showcase/capture.py                          # iPhone, ko/en/ja × dark/light, every ready scene
    python3 native-ios/scripts/showcase/capture.py --device ipad --languages ko --themes dark --scenes image-viewer,home
    python3 native-ios/scripts/showcase/capture.py --device duo --posture open    # set the hinge to match first (see below)

Builds once into its own DerivedData (never Xcode's), then runs one test per language × theme. Raw screenshots go to
user_data/marketing/showcase/raw/<device>/<language>-<theme>/<scene>.png with a manifest; compose.py makes the posts from them.
The status bar is set to 9:41, full battery and signal for the run and cleared afterwards.

iPhone Duo: simctl cannot move the hinge, so set it in Simulator (or with Claude's simulator tool) before a run and name it
with --posture closed|open; the screenshots go to raw/duo-<posture>/. The App Store takes 1398 × 2034 (closed) and
2007 × 2853 / 2853 × 2007 (open).
"""
from pathlib import Path
import argparse, datetime, hashlib, json, re, shutil, signal, subprocess, sys, tempfile, time

here = Path(__file__).resolve().parent
native = here.parents[1]
repo = Path(subprocess.check_output(['git', 'rev-parse', '--path-format=absolute', '--git-common-dir'], cwd=here, text=True).strip()).parent
root = repo / 'user_data' / 'marketing' / 'showcase'

# Simulators by name: the App Store's 6.9" and 13" sizes. Found fresh each run, since simulators come and go.
DEVICES = {'iphone': 'iPhone 18 Pro Max', 'ipad': 'iPad Pro 13-inch (M5)', 'duo': 'iPhone Duo',
           # Further sizes for layout reviews (docs/plans/large-screen.md), not for the stores.
           'ipad11': 'iPad Pro 11-inch (M5)', 'ipadmini': 'iPad mini (A20 Pro)'}

parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument('--device', choices=list(DEVICES), default='iphone')
parser.add_argument('--posture', choices=['closed', 'open'], help='iPhone Duo only: the hinge position set before the run')
parser.add_argument('--udid', help='A simulator to use instead of the one named for --device')
parser.add_argument('--languages', default='ko,en,ja')
parser.add_argument('--themes', default='dark,light')
parser.add_argument('--scenes', help='Comma-separated scene ids; every ready scene by default')
parser.add_argument('--landscape', action='store_true', help='Turn the device on its side (left) before each scene')
parser.add_argument('--out', help='Folder for raw/<device>/… instead of the marketing showcase folder (layout reviews)')
parser.add_argument('--skip-build', action='store_true', help='Reuse the last build')
args = parser.parse_args()
if (args.device == 'duo') != bool(args.posture): sys.exit('--posture goes with --device duo, and duo needs it')
label = (f'duo-{args.posture}' if args.posture else args.device) + ('-landscape' if args.landscape else '')


def run(command, **kwargs):
    print('$', ' '.join(map(str, command)), flush=True)
    return subprocess.run(command, check=True, **kwargs)


def simulator(name):
    devices = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', 'available', '-j']))['devices']
    found = [d for runtime, list_ in devices.items() if 'iOS' in runtime for d in list_ if d['name'] == name]
    if not found: sys.exit(f'No available simulator named {name!r}; pass --udid')
    return found[-1]['udid']


catalog = json.loads((here / 'scenes.json').read_text())['scenes']
wanted = set(args.scenes.split(',')) if args.scenes else None
scenes = [s for s in catalog if (s['id'] in wanted if wanted else s['status'] == 'ready')]
missing = wanted - {s['id'] for s in scenes} if wanted else set()
if missing: sys.exit(f'Unknown scenes: {sorted(missing)}')
# A "review" scene (layout reviews, not the stores) runs only when named.
not_ready = [s['id'] for s in scenes if s['status'] not in ('ready', 'review')]
if not_ready: sys.exit(f'Scenes without capture steps yet: {not_ready}')

assets = root / 'assets'
if (any(s.get('needs') == 'library' for s in scenes) and not (assets / 'library.json').exists()) or \
        (any(s.get('needs') == 'catalog' for s in scenes) and not (assets / 'catalog-en.json').exists()):
    run([sys.executable, str(here / 'build_assets.py')])

udid = args.udid or simulator(DEVICES[args.device])
derived = root / 'build' / 'DerivedData'
project = native / 'TEGNAL.xcodeproj'
destination = f'platform=iOS Simulator,id={udid}'
subprocess.run(['xcrun', 'simctl', 'boot', udid], capture_output=True)
run(['xcrun', 'simctl', 'bootstatus', udid, '-b'], capture_output=True)
if not args.skip_build:
    run(['xcodebuild', 'build-for-testing', '-project', str(project), '-scheme', 'TEGNAL', '-testPlan', 'UI', '-destination', destination,
         '-derivedDataPath', str(derived), '-quiet'])

run(['xcrun', 'simctl', 'status_bar', udid, 'override', '--time', '9:41', '--dataNetwork', 'wifi', '--wifiMode', 'active', '--wifiBars', '3',
     '--cellularMode', 'active', '--cellularBars', '4', '--batteryState', 'charged', '--batteryLevel', '100'])
stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
runs = root / 'runs' / stamp
runs.mkdir(parents=True, exist_ok=True)
head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=here, text=True).strip()
dirty = bool(subprocess.check_output(['git', 'status', '--porcelain', '--', str(native)], cwd=here, text=True).strip())
version = re.search(r'MARKETING_VERSION = ([^;]+);', (project / 'project.pbxproj').read_text())[1]
build = re.search(r'CURRENT_PROJECT_VERSION = ([^;]+);', (project / 'project.pbxproj').read_text())[1]
failures = []
try:
    for language in args.languages.split(','):
        for theme in args.themes.split(','):
            chosen = [s for s in scenes if language in s.get('languages', [language])]
            if not chosen: continue
            variant = f'{language}-{theme}'
            plan = runs / f'plan-{variant}.json'
            plan.write_text(json.dumps(dict(language=language, theme=theme, assets=str(assets), posture=args.posture, orientation='landscape' if args.landscape else 'portrait',
                                            scenes=[dict(id=s['id'], args=s['args']) for s in chosen]), ensure_ascii=False, indent=1))
            run(['xcrun', 'simctl', 'ui', udid, 'appearance', theme])
            result = runs / f'{variant}.xcresult'
            # Scenes marked "video" are also recorded: the whole run is filmed, then each is cut out between the
            # start and end marks the test writes (plan-<variant>.json.marks, Mac clock on both sides).
            recording = None
            if any(s.get('video') for s in chosen):
                film = runs / f'{variant}.mov'
                # An iPhone Duo has two displays: film the one lit in this posture (inner "LCD-1" open, outer "LCD" closed).
                display = {'open': ['--display=LCD-1'], 'closed': ['--display=LCD']}.get(args.posture, []) if args.device == 'duo' else []
                recording = subprocess.Popen(['xcrun', 'simctl', 'io', udid, 'recordVideo', '--codec', 'h264', *display, '--force', str(film)],
                                             stderr=subprocess.PIPE, text=True)
                for line in recording.stderr:
                    if 'Recording started' in line: break
                filmed_from = time.time()
            test = subprocess.run(['xcodebuild', 'test-without-building', '-project', str(project), '-scheme', 'TEGNAL', '-testPlan', 'UI',
                                   '-destination', destination, '-derivedDataPath', str(derived), '-resultBundlePath', str(result),
                                   '-only-testing:TEGNALUITests/ShowcaseUITests/testShowcase', '-quiet'],
                                  env={**__import__('os').environ, 'TEST_RUNNER_SHOWCASE_PLAN': str(plan)})
            if test.returncode: failures.append(variant)
            if recording:
                recording.send_signal(signal.SIGINT); recording.wait()
            exported = runs / f'{variant}-attachments'
            run(['xcrun', 'xcresulttool', 'export', 'attachments', '--path', str(result), '--output-path', str(exported)], capture_output=True)
            folder = (Path(args.out).resolve() if args.out else root / 'raw') / label / variant
            folder.mkdir(parents=True, exist_ok=True)
            records = []
            for case in json.loads((exported / 'manifest.json').read_text()):
                for item in case.get('attachments', []):
                    match = re.match(r'showcase:?([a-z0-9-]+)_\d+_', item.get('suggestedHumanReadableName', ''))
                    if not match: continue
                    target = folder / f'{match[1]}.png'
                    shutil.copy2(exported / item['exportedFileName'], target)
                    records.append(dict(scene=match[1], file=target.name, sha256=hashlib.sha256(target.read_bytes()).hexdigest()))
            marks = Path(str(plan) + '.marks')
            if recording and marks.exists():
                times = {}
                for line in marks.read_text().split('\n'):
                    if line.strip():
                        scene, name, when = line.split(' ')
                        times[(scene, name)] = float(when) - filmed_from
                for s in chosen:
                    if s.get('video') and (s['id'], 'start') in times and (s['id'], 'end') in times:
                        target = folder / f"{s['id']}.mp4"
                        start, end = times[(s['id'], 'start')], times[(s['id'], 'end')]
                        # The simulator films only when the screen changes: fps=60 holds each frame until the next, and
                        # seeking after -i cuts at the exact moment rather than the nearest key frame.
                        run(['ffmpeg', '-y', '-loglevel', 'error', '-i', str(film), '-ss', f'{start:.2f}', '-t', f'{end - start:.2f}',
                             '-vf', 'fps=60', '-c:v', 'libx264', '-preset', 'slow', '-crf', '18', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', '-an', str(target)])
                        records.append(dict(scene=s['id'], file=target.name, sha256=hashlib.sha256(target.read_bytes()).hexdigest()))
            # A partial run (--scenes) keeps the other scenes' records.
            if (folder / 'manifest.json').exists():
                taken = {r['scene'] for r in records}
                records += [r for r in json.loads((folder / 'manifest.json').read_text())['files'] if r['scene'] not in taken and (folder / r['file']).exists()]
            (folder / 'manifest.json').write_text(json.dumps(dict(
                device=DEVICES[args.device], posture=args.posture, udid=udid, language=language, theme=theme, captured=stamp, app_version=version, build=build,
                git_head=head, uncommitted_changes=dirty, run=str(runs), files=records), ensure_ascii=False, indent=1) + '\n')
            print(f'{variant}: {len(records)}/{len(chosen)} scenes', flush=True)
finally:
    subprocess.run(['xcrun', 'simctl', 'status_bar', udid, 'clear'])
if failures:
    sys.exit(f'Some scenes did not reach their screen in: {failures} (see {runs})')
