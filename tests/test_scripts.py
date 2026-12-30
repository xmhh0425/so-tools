"""Run the actual shell entry points with temporary settings and a fake curl."""
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / 'tests/fixtures/settings-mixed.json'


def handlers(settings, event):
    return [handler for group in settings.get('hooks', {}).get(event, [])
            for handler in group.get('hooks', [])]


class ScriptTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='cc-tools-test-')
        self.root = Path(self.directory.name)
        self.settings = self.root / '.claude/settings.json'
        self.environment = {**os.environ, 'CC_TOOLS_SETTINGS_PATH': str(self.settings)}

    def tearDown(self):
        self.directory.cleanup()

    def run_script(self, path, payload='', *, check=True, environment=None):
        return subprocess.run(['bash', str(path)], input=payload, text=True,
                              capture_output=True, check=check, timeout=10,
                              env=environment or self.environment)

    def repair(self, **kwargs):
        return self.run_script(ROOT / 'fix-settings.sh', **kwargs)

    def test_first_install_and_repeat_are_idempotent(self):
        self.repair()
        first = self.settings.read_bytes()
        settings = json.loads(first)
        self.assertEqual(set(settings['hooks']), {'Stop', 'Notification', 'StopFailure', 'UserPromptSubmit'})
        for event in settings['hooks']:
            command = handlers(settings, event)[0]['command']
            self.assertTrue(Path(shlex.split(command)[1]).is_file())
        self.repair()
        self.assertEqual(self.settings.read_bytes(), first)
        self.assertEqual(self.settings.with_suffix('.json.bak').read_bytes(), first)

    def test_mixed_hooks_keep_other_tools_and_native_http(self):
        self.settings.parent.mkdir()
        self.settings.write_bytes(FIXTURE.read_bytes())
        self.repair()
        settings = json.loads(self.settings.read_text())
        original = json.loads(FIXTURE.read_text())
        self.assertEqual(settings['env'], original['env'])
        self.assertEqual(settings['hooks']['SessionStart'], original['hooks']['SessionStart'])
        self.assertEqual(settings['hooks']['Stop'][0]['custom'], 'preserve-group')
        self.assertIn({'type': 'command', 'command': 'other-tool --stop', 'timeout': 12}, handlers(settings, 'Stop'))
        self.assertIn({'type': 'http', 'url': 'https://example.invalid/hook/stop'}, handlers(settings, 'Stop'))
        self.assertIn({'type': 'http', 'url': 'http://127.0.0.1:18765/hook/stop', 'timeout': 4}, handlers(settings, 'Stop'))
        self.assertFalse(any('notify-cc-tools.sh' in h.get('command', '') for h in handlers(settings, 'Stop')))
        self.assertEqual(settings['statusLine']['refreshInterval'], 9)
        self.assertEqual(settings['statusLine']['padding'], 2)
        self.assertEqual(handlers(settings, 'PreToolUse'), [{'type': 'command', 'command': 'other-tool --skill'}])
        self.assertNotIn('UserPromptExpansion', settings['hooks'])
        self.assertEqual(self.settings.with_suffix('.json.bak').read_bytes(), FIXTURE.read_bytes())
        first = self.settings.read_bytes()
        self.repair()
        self.assertEqual(self.settings.read_bytes(), first)

    def test_invalid_settings_are_never_overwritten(self):
        self.settings.parent.mkdir()
        for text in ['{broken', '[]', 'null', '{"hooks": []}', '{} {}', '']:
            with self.subTest(text=text):
                self.settings.write_text(text)
                self.assertNotEqual(self.repair(check=False).returncode, 0)
                self.assertEqual(self.settings.read_text(), text)
                self.assertFalse(self.settings.with_suffix('.json.bak').exists())
                self.assertEqual(list(self.settings.parent.glob('*.tmp.*')), [])

    def test_path_with_spaces_and_apostrophe_is_executable(self):
        repository = self.root / "a project's tools"
        repository.mkdir()
        shutil.copy2(ROOT / 'fix-settings.sh', repository / 'fix-settings.sh')
        shutil.copytree(ROOT / 'statusline', repository / 'statusline')
        shutil.copytree(ROOT / 'notify', repository / 'notify')
        self.run_script(repository / 'fix-settings.sh')
        settings = json.loads(self.settings.read_text())
        command = shlex.split(settings['statusLine']['command'])
        self.assertEqual(command[1], str(repository / 'statusline/statusline.sh'))
        result = subprocess.run(command, input='{}', text=True, capture_output=True, check=True, timeout=10)
        self.assertIn('Model:', result.stdout)

    def test_notification_bridge_routes_events_and_validates_port(self):
        executable = self.root / 'bin/curl'
        executable.parent.mkdir()
        executable.write_text('#!/bin/bash\n'
                              'printf \'%s\\0\' "$@" > "$CURL_CAPTURE.tmp"\n'
                              '/bin/mv "$CURL_CAPTURE.tmp" "$CURL_CAPTURE"\n')
        executable.chmod(0o700)
        port = self.root / 'port'
        environment = {**self.environment, 'PATH': str(executable.parent) + os.pathsep + os.environ['PATH'],
                       'CC_TOOLS_PORT_FILE': str(port)}
        for index, (event, path, value, expected) in enumerate([
            ('Stop', 'stop', '23456\n', 23456),
            ('Notification', 'notification', 'invalid', 18765),
            ('StopFailure', 'stopfailure', '70000', 18765),
            ('UserPromptSubmit', 'userpromptsubmit', '23456', 23456),
            ('Stop', 'stop', '00080', 80),
            ('Stop', 'stop', '0', 18765),
        ]):
            with self.subTest(event=event, port=value):
                capture = self.root / f'curl-{index}.args'
                environment['CURL_CAPTURE'] = str(capture)
                port.write_text(value)
                payload = json.dumps({'hook_event_name': event, 'message': '多行\n测试'})
                self.run_script(ROOT / 'notify/notify-cc-tools.sh', payload, environment=environment)
                deadline = time.monotonic() + 3
                while not capture.exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
                args = capture.read_bytes().decode().split('\0')[:-1]
                self.assertIn(f'http://127.0.0.1:{expected}/hook/{path}', args)
                self.assertEqual(args[args.index('--data-binary') + 1], payload)
                self.assertEqual(args[args.index('--noproxy') + 1], '*')
                self.assertIn('--max-time', args)
        for payload in ['{broken', '{}', '{"hook_event_name":"SessionStart"}']:
            self.assertEqual(self.run_script(ROOT / 'notify/notify-cc-tools.sh', payload, environment=environment).returncode, 0)

    def test_osc_notification_outputs_valid_terminal_sequence(self):
        result = self.run_script(ROOT / 'notify/notify-osc.sh', json.dumps({'message': '需要输入'}))
        self.assertEqual(json.loads(result.stdout)['terminalSequence'], '\x1b]777;notify;Claude Code;需要输入\x07')

    def test_statusline_supports_proxy_and_unknown_models(self):
        for model_id, name, overrides, expected in [
            ('custom-model', 'Custom Model', {}, 'Custom Model'),
            ('claude-sonnet-4-6', 'Sonnet', {'ANTHROPIC_DEFAULT_SONNET_MODEL_NAME': 'Proxy Sonnet'}, 'Proxy Sonnet'),
        ]:
            with self.subTest(model=model_id):
                result = self.run_script(ROOT / 'statusline/statusline.sh', json.dumps({
                    'model': {'id': model_id, 'display_name': name},
                    'effort': {'level': 'high'}, 'context_window': {'used_percentage': 21},
                }), environment={**self.environment, **overrides})
                plain = re.sub(r'\x1b\[[0-9;]*m', '', result.stdout)
                self.assertIn(f'Model: {expected} [high]', plain)
                self.assertIn('21%', plain)
                self.assertEqual(len(plain.splitlines()), 3)

    def test_statusline_reads_skills_from_transcript_without_hooks(self):
        transcript = self.root / 'transcript.jsonl'
        entries = [
            {'type': 'user', 'message': {'role': 'user', 'content': 'hello'}},
            {'type': 'assistant', 'message': {'content': [{'type': 'tool_use', 'name': 'Skill', 'input': {'skill': 'first'}}]}},
            {'type': 'assistant', 'message': {'content': [{'type': 'tool_use', 'name': 'Skill', 'input': {'skill': 'second'}}]}},
        ]
        transcript.write_text(''.join(json.dumps(row, separators=(',', ':')) + '\n' for row in entries))
        result = self.run_script(ROOT / 'statusline/statusline.sh', json.dumps({'transcript_path': str(transcript)}))
        plain = re.sub(r'\x1b\[[0-9;]*m', '', result.stdout)
        self.assertIn('Latest: C:second', plain)
        self.assertIn('Skills: first > second', plain)


if __name__ == '__main__':
    unittest.main()
