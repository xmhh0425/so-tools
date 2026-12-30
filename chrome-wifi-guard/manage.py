#!/usr/bin/env python3
"""Build and deploy the local Chrome WiFi Guard without editing Chrome preferences."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parent
BUILD = ROOT / '.build'
HOME = Path.home()
SUPPORT = HOME / 'Library/Application Support/Chrome WiFi Guard'
EXTENSION_DIR = HOME / 'AI/chrome_extensions/laver-wifi-guard'
APP = HOME / 'Applications/Chrome WiFi Guard.app'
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


def build():
    BUILD.mkdir(exist_ok=True)
    app = BUILD / APP.name
    if app.exists():
        shutil.rmtree(app)
    macos = app / 'Contents/MacOS'
    resources = app / 'Contents/Resources'
    macos.mkdir(parents=True)
    resources.mkdir()
    shutil.copy2(ROOT / 'native/Info.plist', app / 'Contents/Info.plist')
    shutil.copy2(ROOT / 'policy.json', resources / 'policy.json')
    run('/usr/bin/xcrun', 'swiftc', '-swift-version', '5', '-Onone',
        '-target', f'{os.uname().machine}-apple-macosx13.0',
        '-framework', 'AppKit', '-framework', 'CoreWLAN', '-framework', 'CoreLocation',
        ROOT / 'native/main.swift', '-o', macos / 'ChromeWiFiGuard')
    run('/usr/bin/codesign', '--force', '--sign', '-', '--identifier', AGENT_NAME,
        '--requirements', f'=designated => identifier "{AGENT_NAME}"', app)
    run('/usr/bin/codesign', '--verify', '--strict', app)
    deployed_extension = BUILD / 'extension'
    if deployed_extension.exists():
        shutil.rmtree(deployed_extension)
    shutil.copytree(ROOT / 'extension', deployed_extension)
    manifest = json.loads((deployed_extension / 'manifest.json').read_text())
    manifest['key'] = (ROOT / 'extension/public-key.txt').read_text().strip()
    write_json(deployed_extension / 'manifest.json', manifest)
    write_json(deployed_extension / 'rules.json', [{
        'id': 1, 'priority': 1, 'action': {'type': 'block'},
        'condition': {'urlFilter': '*', 'resourceTypes': RESOURCE_TYPES},
    }])
    shutil.copy2(ROOT / 'policy.json', deployed_extension / 'policy.json')
    print(json.dumps({'build': str(app), 'extension': str(deployed_extension),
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
    if not (BUILD / APP.name).is_dir():
        raise SystemExit('请先运行 manage.py build。')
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
    shutil.copytree(BUILD / APP.name, APP)
    destination = EXTENSION_DIR
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists():
        shutil.rmtree(destination)
    shutil.copytree(BUILD / 'extension', destination)
    shutil.copy2(ROOT / 'policy.json', SUPPORT / 'policy.json')
    write_json(HOST_PATH, {
        'name': HOST_NAME, 'description': 'Local WiFi state for Laver WiFi Guard',
        'path': str(APP / 'Contents/MacOS/ChromeWiFiGuard'), 'type': 'stdio',
        'allowed_origins': [f'chrome-extension://{extension_id()}/'],
    })
    AGENT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with AGENT_PATH.open('wb') as f:
        plistlib.dump({'Label': AGENT_NAME,
                       'ProgramArguments': ['/usr/bin/open', '-g', str(APP)],
                       'RunAtLoad': True}, f)
    run('/bin/launchctl', 'bootstrap', DOMAIN, AGENT_PATH)
    print(json.dumps({'installed_app': str(APP), 'extension_directory': str(destination),
                      'extension_id': extension_id(), 'target': target,
                      'next_step': '在目标资料的 chrome://extensions 中加载该扩展目录；在辅助程序中允许读取 WiFi 名称。'},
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
    args = parser.parse_args()
    globals()[args.command]()
