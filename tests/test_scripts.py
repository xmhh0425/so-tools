"""Exercise the public wrapper and the status line inside the actual app bundle."""
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = Path(os.environ.get('SO_TOOLS_APP', ROOT / '.build/SoTools/Build/Products' /
                          os.environ.get('CONFIGURATION', 'Debug') / 'So Tools.app'))
FIXTURE = ROOT / 'tests/fixtures/settings-mixed.json'


def handlers(settings, event):
    return [handler for group in settings.get('hooks', {}).get(event, [])
            for handler in group.get('hooks', [])]


class ScriptTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='so-tools-test-')
        self.root = Path(self.directory.name)
        self.settings = self.root / '.claude/settings.json'
        self.environment = {**os.environ, 'CC_TOOLS_SETTINGS_PATH': str(self.settings),
                            'CC_TOOLS_PORT_FILE': str(self.root / 'port'), 'SO_TOOLS_APP': str(APP)}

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
        self.assertEqual(set(settings), {'statusLine'})
        self.assertEqual(shlex.split(settings['statusLine']['command']),
                         ['bash', str(APP / 'Contents/Resources/statusline.sh')])
        self.repair()
        self.assertEqual(self.settings.read_bytes(), first)
        self.assertFalse(self.settings.with_suffix('.json.bak').exists())

    def test_mixed_hooks_keep_other_tools_and_custom_statusline(self):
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
        self.assertNotIn({'type': 'http', 'url': 'http://127.0.0.1:18765/hook/stop', 'timeout': 4}, handlers(settings, 'Stop'))
        self.assertEqual(settings['statusLine'], original['statusLine'])
        self.assertEqual(handlers(settings, 'Notification'), [{'type': 'command', 'command': 'other-tool --permission'}])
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
        for text in ['{broken', '[]', 'null', '{"hooks": []}', '{"statusLine": []}', '{} {}', '']:
            with self.subTest(text=text):
                self.settings.write_text(text)
                self.assertNotEqual(self.repair(check=False).returncode, 0)
                self.assertEqual(self.settings.read_text(), text)
                self.assertFalse(self.settings.with_suffix('.json.bak').exists())
                self.assertEqual(list(self.settings.parent.glob('*.tmp.*')), [])

    def test_path_with_spaces_and_apostrophe_is_executable(self):
        copied = self.root / "a project's tools" / APP.name
        shutil.copytree(APP, copied)
        self.repair(environment={**self.environment, 'SO_TOOLS_APP': str(copied)})
        settings = json.loads(self.settings.read_text())
        command = shlex.split(settings['statusLine']['command'])
        self.assertEqual(Path(command[1]).resolve(), (copied / 'Contents/Resources/statusline.sh').resolve())
        result = subprocess.run(command, input='{}', text=True, capture_output=True, check=True, timeout=10)
        self.assertIn('Model:', result.stdout)

    def test_migration_cleans_all_four_events_without_enabling_a_disabled_statusline(self):
        self.settings.parent.mkdir()
        hooks = {event: [{'matcher': '', 'hooks': [
            {'type': 'http', 'url': 'http://127.0.0.1:18765/hook/' + event.lower()},
            {'type': 'command', 'command': 'bash ~/AI/so-tools/notify/notify-cc-tools.sh'},
        ]}] for event in ['Stop', 'StopFailure', 'UserPromptSubmit', 'Notification']}
        self.settings.write_text(json.dumps({'hooks': hooks, 'theme': 'auto'}))
        subprocess.run([str(APP / 'Contents/MacOS/SoTools'), '--migrate-settings'],
                       env=self.environment, check=True, capture_output=True, timeout=10)
        self.assertEqual(json.loads(self.settings.read_text()), {'theme': 'auto'})

    def test_statusline_supports_proxy_and_unknown_models(self):
        for model_id, name, overrides, expected in [
            ('custom-model', 'Custom Model', {}, 'Custom Model'),
            ('claude-sonnet-4-6', 'Sonnet', {'ANTHROPIC_DEFAULT_SONNET_MODEL_NAME': 'Proxy Sonnet'}, 'Proxy Sonnet'),
        ]:
            with self.subTest(model=model_id):
                result = self.run_script(APP / 'Contents/Resources/statusline.sh', json.dumps({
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
        result = self.run_script(APP / 'Contents/Resources/statusline.sh', json.dumps({'transcript_path': str(transcript)}))
        plain = re.sub(r'\x1b\[[0-9;]*m', '', result.stdout)
        self.assertIn('Latest: C:second', plain)
        self.assertIn('Skills: first > second', plain)


if __name__ == '__main__':
    unittest.main()
