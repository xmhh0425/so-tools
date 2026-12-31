"""Test the production extension and native binary in an isolated browser profile."""
import argparse
import contextlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shlex
import shutil
import struct
import tempfile
import threading
import time

from playwright.sync_api import sync_playwright
from websockets.sync.server import serve

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT.parent / '.build'
BINARY = BUILD / 'dist/So Tools.app/Contents/MacOS/SoTools'
EXTENSION = BUILD / 'dist/So Tools.app/Contents/Resources/ChromeExtension'
DEFAULT_BROWSER = Path.home() / '.cache/puppeteer/chrome/mac_arm-148.0.7778.167/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing'


def extension_id():
    import sys
    sys.path.insert(0, str(ROOT))
    import manage
    return manage.extension_id()


class StateFixture:
    def __init__(self, path):
        self.path = path
        self.state = {'verdict': 'unknown', 'reason': 'location_required', 'ssids': []}
        self.enabled = True
        self.revision = 0
        self.stop = threading.Event()
        self.lock = threading.Lock()
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.thread.start()

    def set(self, verdict, reason, ssids, extra=()):
        with self.lock:
            self.state = {'verdict': verdict, 'reason': reason, 'ssids': ssids,
                          'additionalBlockedSSIDs': list(extra)}
            self.enabled = True
        self.write()

    def write(self):
        with self.lock:
            if not self.enabled:
                return
            self.revision += 1
            value = {'protocolVersion': 1, 'updatedAtMs': time.time() * 1000,
                     'helperInstance': 'integration', 'revision': self.revision,
                     'uptimeMs': time.monotonic() * 1000, **self.state}
            temporary = self.path.with_suffix('.tmp')
            temporary.write_text(json.dumps(value))
            temporary.replace(self.path)

    def run(self):
        while not self.stop.is_set():
            self.write()
            self.stop.wait(0.5)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--browser', type=Path, default=DEFAULT_BROWSER)
    parser.add_argument('--headed', action='store_true')
    args = parser.parse_args()
    requests = []
    websocket_messages = []
    report = {'tests': []}

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            requests.append(self.path)
            script = "self.addEventListener('message',e=>e.waitUntil(fetch('/probe/sw-blocked',{cache:'no-store'}).then(r=>r.text()).then(()=>e.ports[0].postMessage({ok:true})).catch(x=>e.ports[0].postMessage({ok:false}))));"
            body = script.encode() if self.path == '/sw.js' else b'<!doctype html><title>WiFi Guard local test</title><body>Loopback only</body>'
            self.send_response(200)
            self.send_header('Content-Type', 'application/javascript' if self.path == '/sw.js' else 'text/html')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    http = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    threading.Thread(target=http.serve_forever, daemon=True).start()
    base = f'http://127.0.0.1:{http.server_address[1]}'

    def ws_handler(connection):
        with contextlib.suppress(Exception):
            for message in connection:
                websocket_messages.append(message)
                connection.send('echo:' + message)

    ws_server = serve(ws_handler, '127.0.0.1', 0)
    threading.Thread(target=ws_server.serve_forever, daemon=True).start()
    ws_url = f'ws://127.0.0.1:{ws_server.socket.getsockname()[1]}'

    def record(name, **values):
        entry = {'test': name, **values}
        report['tests'].append(entry)
        print(json.dumps(entry, ensure_ascii=False), flush=True)

    fixture = None
    context = None
    try:
        with contextlib.ExitStack() as lifetime:
            temporary = lifetime.enter_context(tempfile.TemporaryDirectory(prefix='wifi-guard-integration-'))
            def close_browser():
                if context:
                    with contextlib.suppress(Exception):
                        context.close()
            lifetime.callback(close_browser)
            root = Path(temporary)
            # Chrome generates an indexed ruleset in the unpacked extension directory.
            extension = shutil.copytree(EXTENSION, root / 'extension')
            profile = root / 'profile'
            manifest_path = profile / 'NativeMessagingHosts/com.local.chrome_wifi_guard.json'
            manifest_path.parent.mkdir(parents=True)
            state_path = root / 'state.json'
            bridge = root / 'bridge.sh'
            commands = root / 'commands.bin'
            origin = f'chrome-extension://{extension_id()}/'
            # Keep Chrome's actual first argument and capture acknowledgements on stdin.
            # Test mode suppresses GUI launches and interprocess messages to a real app.
            bridge.write_text(
                '#!/bin/sh\n'
                f'[ "$1" = {shlex.quote(origin)} ] || exit 2\n'
                f'/usr/bin/tee -a {shlex.quote(str(commands))} | '
                f'{shlex.quote(str(BINARY))} "$@" --test-state-file {shlex.quote(str(state_path))}\n'
            )
            bridge.chmod(0o700)
            manifest_path.write_text(json.dumps({
                'name': 'com.local.chrome_wifi_guard', 'description': 'Temporary loopback-only fixture',
                'path': str(bridge), 'type': 'stdio',
                'allowed_origins': [f'chrome-extension://{extension_id()}/'],
            }))
            fixture = StateFixture(state_path)
            lifetime.callback(lambda: (fixture.stop.set(), fixture.thread.join(timeout=3)))
            # Branded Chrome removed --load-extension. Its CDP test loader is
            # ephemeral, so persistence is tested separately using the CfT loader.
            cdp_loader = '/Applications/Google Chrome.app/' in str(args.browser)
            loading_args = ['--enable-unsafe-extension-debugging'] if cdp_loader else [
                f'--disable-extensions-except={extension}', f'--load-extension={extension}']
            report['loader'] = 'ephemeral CDP test loader' if cdp_loader else 'CfT command line'
            browser_args = [*loading_args, '--no-proxy-server', '--disable-background-networking',
                            '--disable-component-update', '--disable-sync']
            with sync_playwright() as playwright:
                extension_loaded = False
                def launch():
                    nonlocal extension_loaded
                    launched = playwright.chromium.launch_persistent_context(
                        str(profile), executable_path=str(args.browser), headless=not args.headed,
                        ignore_default_args=['--disable-extensions'], args=browser_args)
                    if cdp_loader and not extension_loaded:
                        session = launched.browser.new_browser_cdp_session()
                        session.send('Extensions.loadUnpacked', {'path': str(extension)})
                        session.detach()
                        extension_loaded = True
                    return launched

                context = launch()
                report['browser_version'] = context.browser.version
                print('BROWSER_VERSION:', report['browser_version'], flush=True)
                worker = context.service_workers[0] if context.service_workers else context.wait_for_event('serviceworker', timeout=15000)
                page = context.pages[0]

                def status():
                    return worker.evaluate('async () => (await chrome.storage.session.get("status")).status')

                def wait_status(verdict, reason=None, timeout=15000):
                    end = time.monotonic() + timeout / 1000
                    latest = None
                    while time.monotonic() < end:
                        latest = status()
                        if latest and latest.get('verdict') == verdict and latest.get('rulesApplied') and (not reason or latest.get('reason') == reason):
                            return latest
                        page.wait_for_timeout(100)
                    raise AssertionError(f'Status did not become {verdict}/{reason}: {latest}')

                def wait_command(**expected):
                    deadline = time.monotonic() + 5
                    while time.monotonic() < deadline:
                        data = commands.read_bytes()
                        index = 0
                        while index + 4 <= len(data):
                            size, = struct.unpack_from('<I', data, index)
                            index += 4
                            if index + size > len(data):
                                break
                            command = json.loads(data[index:index + size])
                            if all(command.get(key) == value for key, value in expected.items()):
                                return command
                            index += size
                        page.wait_for_timeout(50)
                    raise AssertionError(f'Chrome did not send {expected}')

                def navigation_blocked(url):
                    try:
                        page.goto(url, timeout=5000)
                    except Exception as error:
                        assert 'ERR_BLOCKED_BY_CLIENT' in str(error), str(error)
                        return True
                    raise AssertionError('Expected blocked navigation')

                wait_status('unknown', 'location_required')
                record('unknown_location_blocks_navigation', passed=navigation_blocked(base + '/probe/startup-blocked'))
                fixture.set('allow', 'other_network', ['Test Home'])
                current = wait_status('allow')
                wait_command(type='rules_applied', applied=True, helperInstance='integration',
                             revision=current['revision'], verdict='allow')
                popup = context.new_page()
                popup.goto(origin + 'popup.html')
                popup.get_by_text('允许网页联网', exact=True).wait_for(timeout=5000)
                assert popup.locator('#ssid').inner_text() == 'Test Home'
                assert popup.locator('header img').evaluate('img => img.naturalWidth') == 48
                popup.locator('#recheck').click()
                wait_command(type='refresh')
                popup.locator('#setup').click()
                wait_command(type='open_setup')
                wait_status('allow')
                record('popup_actions_and_allow_confirmation', passed=True)
                page.goto(base + '/app', timeout=5000)
                allowed = page.evaluate('async () => (await fetch("/probe/allowed")).status')
                assert allowed == 200
                record('other_wifi_allows', passed=True)
                page.evaluate('async () => {await navigator.serviceWorker.register("/sw.js");await navigator.serviceWorker.ready;}')
                page.evaluate('url => new Promise((resolve,reject)=>{window.replies=[];window.ws=new WebSocket(url);window.ws.onopen=()=>resolve(true);window.ws.onerror=reject;window.ws.onmessage=e=>window.replies.push(e.data);})', ws_url)
                fixture.set('blocked', 'protected_network', ['ZYQ'])
                current = wait_status('blocked')
                wait_command(type='rules_applied', applied=True, helperInstance='integration',
                             revision=current['revision'], verdict='blocked')
                popup.get_by_text('已阻止新请求', exact=True).wait_for(timeout=5000)
                assert popup.locator('#ssid').inner_text() == 'ZYQ'
                record('popup_and_block_confirmation', passed=True)
                fetched = page.evaluate('async () => {try{await fetch("/probe/fetch-blocked");return true;}catch(_){return false;}}')
                assert fetched is False
                record('zyq_blocks_fetch', passed=True)
                sw = page.evaluate('async () => {const reg=await navigator.serviceWorker.ready;const c=new MessageChannel();const p=new Promise(resolve=>{c.port1.onmessage=e=>resolve(e.data);setTimeout(()=>resolve({timeout:true}),3000)});reg.active.postMessage("test",[c.port2]);return p;}')
                assert sw == {'ok': False}, sw
                record('zyq_blocks_service_worker_fetch', passed=True)
                opened = page.evaluate('url => new Promise(resolve=>{const s=new WebSocket(url);s.onopen=()=>{s.close();resolve(true)};s.onerror=()=>resolve(false);setTimeout(()=>resolve("timeout"),3000);})', ws_url)
                assert opened is False
                record('zyq_blocks_new_websocket', passed=True)
                page.evaluate('() => window.ws.send("existing-after-block")')
                page.wait_for_function('window.replies.includes("echo:existing-after-block")', timeout=3000)
                record('known_limit_existing_websocket_continues', confirmed=True)
                fixture.set('allow', 'other_network', ['Test Home'])
                wait_status('allow')
                assert page.evaluate('async () => (await fetch("/probe/reallowed")).status') == 200
                record('leaving_zyq_restores_requests', passed=True)
                fixture.set('allow', 'other_network', ['Test Home'], extra=['Test Home'])
                wait_status('blocked', 'protected_network')
                popup.get_by_text('ZYQ、Test Home', exact=True).wait_for(timeout=5000)
                assert not page.evaluate('async () => {try {await fetch("/probe/extra-blocked"); return true;} catch (_) {return false;}}')
                record('additional_ssid_overrides_allow', passed=True)
                popup.close()
                fixture.set('allow', 'other_network', ['Test Home'])
                wait_status('allow')
                with fixture.lock:
                    fixture.enabled = False
                wait_status('unknown', 'helper_stale', timeout=14000)
                assert not page.evaluate('async () => {try{await fetch("/probe/stale-blocked");return true;}catch(_){return false;}}')
                record('expired_helper_state_revokes_allow', passed=True)
                fixture.set('allow', 'other_network', ['Test Home'])
                wait_status('allow')
                fixture.set('unknown', 'location_denied', [])
                wait_status('unknown', 'location_denied')
                record('permission_loss_revokes_allow', passed=True)
                # A second browser without the extension remains usable while this one blocks.
                with_context = playwright.chromium.launch(executable_path=str(args.browser), headless=True, args=['--no-proxy-server'])
                try:
                    separate = with_context.new_page()
                    assert separate.goto(base + '/probe/other-profile').status == 200
                    record('separate_profile_unaffected', passed=True)
                finally:
                    with_context.close()
                fixture.set('allow', 'other_network', ['Test Home'])
                wait_status('allow')
                assert len(worker.evaluate('() => chrome.declarativeNetRequest.getSessionRules()')) == 1
                context.close()
                context = None
                if cdp_loader:
                    record('restart_persistence', skipped=True, reason='CDP test loading is ephemeral; use persistent UI installation or CfT to test restart')
                else:
                    fixture.set('unknown', 'location_required', [])
                    context = launch()
                    worker = context.service_workers[0] if context.service_workers else context.wait_for_event('serviceworker', timeout=15000)
                    page = context.pages[0]
                    wait_status('unknown', 'location_required')
                    assert worker.evaluate('() => chrome.declarativeNetRequest.getSessionRules()') == []
                    record('restart_does_not_inherit_allow', passed=navigation_blocked(base + '/probe/restart-blocked'))
                    context.close()
                    context = None
            blocked_paths = [path for path in requests if 'blocked' in path]
            assert blocked_paths == [], blocked_paths
            record('blocked_requests_never_reached_server', passed=True)
    finally:
        if context:
            with contextlib.suppress(Exception):
                context.close()
        if fixture:
            fixture.stop.set()
            fixture.thread.join(timeout=3)
        ws_server.shutdown()
        http.shutdown()
        report['server_requests'] = requests
        report['websocket_messages'] = websocket_messages
        output = BUILD / f'integration-results-{report.get("browser_version", "unknown")}.json'
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
        print('RESULTS:', output, flush=True)


if __name__ == '__main__':
    main()
