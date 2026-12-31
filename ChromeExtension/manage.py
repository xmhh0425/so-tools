#!/usr/bin/env python3
"""Build and deploy So Tools and its Chrome extension."""
import argparse
import base64
import fcntl
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
PROJECT = ROOT.parent
BUILD = PROJECT / '.build'
DIST = BUILD / 'dist'
APP_NAME = 'So Tools.app'
APP_ID = 'com.local.chrome-wifi-guard'
RESOURCE_TYPES = [
    'main_frame', 'sub_frame', 'stylesheet', 'script', 'image', 'font', 'object',
    'xmlhttprequest', 'ping', 'csp_report', 'media', 'websocket', 'webtransport',
    'webbundle', 'other',
]


def extension_id():
    key = base64.b64decode((ROOT / 'extension/public-key.txt').read_text().strip())
    digest = hashlib.sha256(key).hexdigest()[:32]
    return ''.join(chr(ord('a') + int(c, 16)) for c in digest)


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n')


def run(*args, check=True):
    return subprocess.run([str(a) for a in args], check=check)


def read_policy():
    policy = json.loads((ROOT / 'policy.json').read_text())
    names = policy.get('blockedSSIDs')
    timeout = policy.get('heartbeatTimeoutMs')
    if (type(policy.get('version')) is not int or policy['version'] != 1
            or not isinstance(names, list) or not names
            or not all(isinstance(name, str) and 0 < len(name.encode()) <= 32 for name in names)
            or len(names) != len(set(names))
            or not isinstance(timeout, (float, int)) or not 2000 <= timeout <= 15000
            or not all(isinstance(policy.get(key), str) and policy[key] for key in ('targetProfile', 'targetAccount'))):
        raise ValueError('policy.json 中的版本、WiFi 名称、超时或目标资料无效。')
    return policy


def browser_policy(policy):
    return {key: policy[key] for key in ('version', 'blockedSSIDs', 'heartbeatTimeoutMs')}


def package_extension(destination, policy):
    source = ROOT / 'extension'
    shutil.copytree(source, destination, ignore=shutil.ignore_patterns('public-key.txt', '.DS_Store'))
    manifest = json.loads((source / 'manifest.json').read_text())
    manifest['key'] = (source / 'public-key.txt').read_text().strip()
    icon = PROJECT / 'SoTools/SoTools/Assets.xcassets/AppIcon.appiconset/icon_512.png'
    (destination / 'icons').mkdir()
    icons = {}
    for size in (16, 32, 48, 128):
        icons[str(size)] = f'icons/icon{size}.png'
        subprocess.run(['/usr/bin/sips', '-z', str(size), str(size), icon, '--out', destination / icons[str(size)]],
                       check=True, stdout=subprocess.DEVNULL)
    manifest['icons'] = icons
    manifest['action']['default_icon'] = icons
    write_json(destination / 'manifest.json', manifest)
    write_json(destination / 'rules.json', [{
        'id': 1, 'priority': 1, 'action': {'type': 'block'},
        'condition': {'urlFilter': '*', 'resourceTypes': RESOURCE_TYPES},
    }])
    write_json(destination / 'policy.json', browser_policy(policy))


def build(configuration='Release'):
    policy = read_policy()
    BUILD.mkdir(exist_ok=True)
    derived = BUILD / 'SoTools'
    with (BUILD / 'build.lock').open('a') as lock, tempfile.TemporaryDirectory(dir=BUILD) as temporary:
        fcntl.flock(lock, fcntl.LOCK_EX)
        run('/usr/bin/xcodebuild', '-quiet', '-project', PROJECT / 'SoTools/SoTools.xcodeproj',
            '-scheme', 'SoTools', '-configuration', configuration, '-destination', 'generic/platform=macOS',
            '-derivedDataPath', derived, 'CODE_SIGNING_ALLOWED=NO', 'ENABLE_DEBUG_DYLIB=NO', 'build')
        stage = Path(temporary) / 'dist'
        app = stage / APP_NAME
        shutil.copytree(derived / 'Build/Products' / configuration / APP_NAME, app)
        extension = app / 'Contents/Resources/ChromeExtension'
        package_extension(extension, policy)
        files = {str(file.relative_to(extension)): base64.b64encode(hashlib.sha256(file.read_bytes()).digest()).decode()
                 for file in sorted(extension.rglob('*')) if file.is_file()}
        write_json(app / 'Contents/Resources/extension-files.json', files)
        run('/usr/bin/codesign', '--force', '--sign', '-', '--identifier', APP_ID,
            '--requirements', f'=designated => identifier "{APP_ID}"', app)
        run('/usr/bin/codesign', '--verify', '--strict', app)
        # Publish only after verifying the complete signed bundle.
        previous = Path(temporary) / 'previous'
        if DIST.exists():
            DIST.rename(previous)
        try:
            stage.rename(DIST)
        except BaseException:
            if previous.exists():
                previous.rename(DIST)
            raise
    print(json.dumps({'app': str(DIST / APP_NAME), 'extension': str(DIST / APP_NAME / 'Contents/Resources/ChromeExtension'),
                      'extension_id': extension_id()}, ensure_ascii=False))


def manage(command):
    binary = Path(APP_NAME) / 'Contents/MacOS/SoTools'
    executable = DIST / binary
    installed = Path.home() / 'Applications' / binary
    if command != 'install' and installed.is_file():
        executable = installed
    if not executable.is_file():
        raise SystemExit('请先运行 make build。')
    raise SystemExit(run(executable, '--' + command, check=False).returncode)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['build', 'install', 'status', 'uninstall'])
    parser.add_argument('--configuration', choices=['Debug', 'Release'], default='Release')
    args = parser.parse_args()
    if args.command == 'build':
        build(args.configuration)
    else:
        manage(args.command)
