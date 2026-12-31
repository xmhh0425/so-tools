#!/usr/bin/env python3
"""Build and deploy So Tools and its Chrome extension."""
import argparse
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
PROJECT = ROOT.parent
BUILD = PROJECT / '.build'
DIST = BUILD / 'dist'
HOME = Path.home()
SUPPORT = HOME / 'Library/Application Support/Chrome WiFi Guard'
EXTENSION_DIR = HOME / 'AI/chrome_extensions/laver-wifi-guard'
APP = HOME / 'Applications/So Tools.app'
HOST_NAME = 'com.local.chrome_wifi_guard'
HOST_PATH = HOME / f'Library/Application Support/Google/Chrome/NativeMessagingHosts/{HOST_NAME}.json'
AGENT_NAME = 'com.local.chrome-wifi-guard'
AGENT_PATH = HOME / f'Library/LaunchAgents/{AGENT_NAME}.plist'
DOMAIN = f'gui/{os.getuid()}'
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
        app = stage / APP.name
        shutil.copytree(derived / 'Build/Products' / configuration / APP.name, app)
        run('/usr/bin/codesign', '--force', '--sign', '-', '--identifier', AGENT_NAME,
            '--requirements', f'=designated => identifier "{AGENT_NAME}"', app)
        run('/usr/bin/codesign', '--verify', '--strict', app)
        package_extension(stage / 'extension', policy)
        # Publish a matched pair only after both products are complete.
        previous = Path(temporary) / 'previous'
        if DIST.exists():
            DIST.rename(previous)
        try:
            stage.rename(DIST)
        except BaseException:
            if previous.exists():
                previous.rename(DIST)
            raise
    print(json.dumps({'app': str(DIST / APP.name), 'extension': str(DIST / 'extension'),
                      'extension_id': extension_id()}, ensure_ascii=False))


def verify_target():
    policy = json.loads((ROOT / 'policy.json').read_text())
    state_path = HOME / 'Library/Application Support/Google/Chrome/Local State'
    state = json.loads(state_path.read_text())
    target = state.get('profile', {}).get('info_cache', {}).get(policy['targetProfile'])
    if not target or target.get('user_name') != policy['targetAccount']:
        raise SystemExit('目标 Chrome 资料与 policy.json 不符，停止安装。')
    return {'directory': policy['targetProfile'], 'name': target['name'],
            'account': target['user_name']}


def install():
    target = verify_target()
    if not (DIST / APP.name).is_dir():
        raise SystemExit('请先运行 manage.py build。')
    if APP.exists() and plistlib.loads((APP / 'Contents/Info.plist').read_bytes()).get('CFBundleIdentifier') != AGENT_NAME:
        raise SystemExit(f'{APP} 已被其他应用占用。')
    SUPPORT.mkdir(parents=True, exist_ok=True, mode=0o700)
    SUPPORT.chmod(0o700)
    APP.parent.mkdir(exist_ok=True)
    run('/bin/launchctl', 'bootout', f'{DOMAIN}/{AGENT_NAME}', check=False)
    # Only the application installed by this project is replaced. Chrome stays open.
    subprocess.run(['/usr/bin/osascript', '-e',
                    f'if application id "{AGENT_NAME}" is running then tell application id "{AGENT_NAME}" to quit'],
                   capture_output=True, timeout=10)
    if APP.exists():
        shutil.rmtree(APP)
    shutil.copytree(DIST / APP.name, APP)
    destination = EXTENSION_DIR
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists():
        shutil.rmtree(destination)
    shutil.copytree(DIST / 'extension', destination)
    shutil.copy2(ROOT / 'policy.json', SUPPORT / 'policy.json')
    write_json(HOST_PATH, {
        'name': HOST_NAME, 'description': 'So Tools WiFi state',
        'path': str(APP / 'Contents/MacOS/SoTools'), 'type': 'stdio',
        'allowed_origins': [f'chrome-extension://{extension_id()}/'],
    })
    AGENT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with AGENT_PATH.open('wb') as f:
        plistlib.dump({'Label': AGENT_NAME,
                       'ProgramArguments': ['/usr/bin/open', '-g', str(APP), '--args', '--background'],
                       'RunAtLoad': True}, f)
    run('/bin/launchctl', 'bootstrap', DOMAIN, AGENT_PATH)
    print(json.dumps({'installed_app': str(APP), 'extension_directory': str(destination),
                      'extension_id': extension_id(), 'target': target,
                      'next_step': '在目标资料的 chrome://extensions 中加载该扩展目录；在 So Tools 中允许读取 WiFi 名称。'},
                     ensure_ascii=False, indent=2))


def status():
    print(json.dumps({'app_exists': APP.is_dir(), 'native_host_exists': HOST_PATH.is_file(),
                      'extension_exists': (EXTENSION_DIR / 'manifest.json').is_file(),
                      'extension_id': extension_id(), 'target': verify_target()},
                     ensure_ascii=False, indent=2))
    state = SUPPORT / 'status.json'
    if state.exists():
        print(state.read_text())


def uninstall():
    run('/bin/launchctl', 'bootout', f'{DOMAIN}/{AGENT_NAME}', check=False)
    subprocess.run(['/usr/bin/osascript', '-e',
                    f'if application id "{AGENT_NAME}" is running then tell application id "{AGENT_NAME}" to quit'],
                   capture_output=True, timeout=10)
    for file in [HOST_PATH, AGENT_PATH]:
        file.unlink(missing_ok=True)
    print('已停用自动启动与本机消息注册。请在 Chrome 中删除扩展后，再按需删除应用和其数据目录。')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['build', 'install', 'status', 'uninstall'])
    parser.add_argument('--configuration', choices=['Debug', 'Release'], default='Release')
    args = parser.parse_args()
    if args.command == 'build':
        build(args.configuration)
    else:
        globals()[args.command]()
