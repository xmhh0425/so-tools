"""Exercise the real compiled Native Messaging bridge over framed stdio."""
import json
import os
from pathlib import Path
import select
import struct
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT.parent / '.build/dist/So Tools.app/Contents/MacOS/SoTools'


class NativeBridgeTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='wifi-guard-native-test-')
        self.state = Path(self.directory.name) / 'status.json'
        self.process = None

    def tearDown(self):
        if self.process:
            self.process.stdin.close()
            try:
                self.process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
            self.process.stdout.close()
            self.process.stderr.close()
        self.directory.cleanup()

    def start(self, mode='--native-host'):
        self.process = subprocess.Popen([str(BINARY), mode, '--test-state-file', str(self.state)],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def write_state(self, **changes):
        value = {'protocolVersion': 1, 'updatedAtMs': time.time() * 1000,
                 'uptimeMs': time.monotonic() * 1000, 'verdict': 'allow',
                 'reason': 'other_network', 'ssids': ['Test Home']}
        value.update(changes)
        self.state.write_text(json.dumps(value))

    def read_exact(self, length):
        result = bytearray()
        end = time.monotonic() + 4
        while len(result) < length:
            ready, _, _ = select.select([self.process.stdout], [], [], max(0, end - time.monotonic()))
            self.assertTrue(ready, 'Native bridge did not respond')
            data = os.read(self.process.stdout.fileno(), length - len(result))
            self.assertTrue(data, 'Native bridge exited before a complete response')
            result.extend(data)
        return bytes(result)

    def message(self):
        size, = struct.unpack('<I', self.read_exact(4))
        self.assertLess(size, 100000)
        return json.loads(self.read_exact(size))

    def send(self, **value):
        body = json.dumps(value).encode()
        self.process.stdin.write(struct.pack('<I', len(body)) + body)
        self.process.stdin.flush()

    def message_until(self, predicate):
        end = time.monotonic() + 4
        while time.monotonic() < end:
            message = self.message()
            if predicate(message):
                return message
        self.fail('Native bridge did not return the expected message')

    def test_missing_state_is_unknown(self):
        self.start()
        self.assertEqual(self.message()['reason'], 'helper_missing')

    def test_fresh_other_wifi_allows(self):
        self.write_state()
        self.start()
        message = self.message()
        self.assertEqual(message['verdict'], 'allow')
        self.assertLess(message['helperAgeMs'], 3000)
        self.assertEqual(message['protocolVersion'], 1)

    def test_protected_name_overrides_allow_flag(self):
        self.write_state(ssids=['Test Home', 'ZYQ'])
        self.start()
        self.assertEqual(self.message()['verdict'], 'blocked')

    def test_chrome_origin_uses_headless_bridge_and_preserves_revision(self):
        self.write_state(helperInstance='menu', revision=13, additionalBlockedSSIDs=['Test Home'])
        self.start('chrome-extension://lphkbhcknlidbkacphibjmdpmleccilj/')
        message = self.message()
        self.assertEqual(message['helperInstance'], 'menu')
        self.assertEqual(message['revision'], 13)
        self.assertEqual(message['verdict'], 'blocked')
        self.assertEqual(message['blockedSSIDs'], ['ZYQ', 'Test Home'])

    def test_unregistered_chrome_origin_is_rejected_without_launching_ui(self):
        self.start('chrome-extension://other/')
        self.assertEqual(self.process.wait(timeout=3), 2)

    def test_invalid_local_policy_never_allows(self):
        self.write_state(additionalBlockedSSIDs='Test Home')
        self.start()
        self.assertEqual(self.message()['verdict'], 'unknown')

    def test_stale_uptime_is_unknown_even_with_current_wall_clock(self):
        self.write_state(uptimeMs=(time.monotonic() - 20) * 1000)
        self.start()
        self.assertEqual(self.message()['reason'], 'helper_stale')

    def test_stale_state_is_unknown(self):
        self.write_state(updatedAtMs=(time.time() - 20) * 1000)
        self.start()
        self.assertEqual(self.message()['reason'], 'helper_stale')

    def test_deliberate_quit_stays_blocked_without_triggering_auto_launch(self):
        self.write_state(verdict='unknown', reason='helper_stopped', ssids=[],
                         updatedAtMs=(time.time() - 20) * 1000)
        self.start()
        self.assertEqual(self.message()['reason'], 'helper_stopped')

    def test_empty_ssid_never_allows(self):
        self.write_state(ssids=[])
        self.start()
        self.assertEqual(self.message()['verdict'], 'unknown')

    def test_protection_actions_share_state_with_the_browser_session(self):
        self.write_state()
        self.start()
        self.message()
        session = '11111111-1111-1111-1111-111111111111'
        self.send(type='browser_session', session=session)
        self.message_until(lambda value: value.get('mode') == 'enabled')
        request_id = 'pause-request'
        self.send(type='protection', action='session', requestId=request_id)
        paused = self.message_until(lambda value: value.get('reply', {}).get('requestId') == request_id)
        self.assertTrue(paused['reply']['ok'])
        self.assertEqual(paused['mode'], 'session')
        self.assertEqual(paused['session'], session)
        stored = json.loads((self.state.parent / 'protection.json').read_text())
        self.assertEqual(stored, {'mode': 'session', 'session': session})
        request_id = 'resume-request'
        self.send(type='protection', action='enable', requestId=request_id)
        resumed = self.message_until(lambda value: value.get('reply', {}).get('requestId') == request_id)
        self.assertTrue(resumed['reply']['ok'])
        self.assertEqual(resumed['mode'], 'enabled')

    def test_session_pause_without_browser_session_is_rejected(self):
        self.start()
        self.message()
        self.send(type='protection', action='session', requestId='invalid-session')
        response = self.message_until(lambda value: value.get('reply', {}).get('requestId') == 'invalid-session')
        self.assertFalse(response['reply']['ok'])
        self.assertEqual(response['mode'], 'enabled')

    def test_expired_or_foreign_session_pause_is_reported_as_enabled(self):
        session = '11111111-1111-1111-1111-111111111111'
        for protection in [
            {'mode': 'timed', 'untilMs': int(time.time() * 1000) - 1},
            {'mode': 'session', 'session': '22222222-2222-2222-2222-222222222222'},
        ]:
            with self.subTest(protection=protection):
                self.tearDown()
                self.setUp()
                self.state.parent.mkdir(parents=True, exist_ok=True)
                (self.state.parent / 'protection.json').write_text(json.dumps(protection))
                self.start()
                self.send(type='browser_session', session=session)
                message = self.message_until(lambda value: value.get('mode') == 'enabled')
                self.assertIsNone(message.get('session'))

    def test_invalid_json_never_allows(self):
        self.state.write_text('{broken')
        self.start()
        self.assertEqual(self.message()['verdict'], 'unknown')

    def test_oversized_command_terminates_bridge(self):
        self.start()
        self.message()
        self.process.stdin.write(struct.pack('<I', 65537))
        self.process.stdin.flush()
        self.assertEqual(self.process.wait(timeout=3), 0)

    def test_eof_terminates_bridge(self):
        self.start()
        self.message()
        self.process.stdin.close()
        self.assertEqual(self.process.wait(timeout=3), 0)


if __name__ == '__main__':
    unittest.main()
