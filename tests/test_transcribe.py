import concurrent.futures
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / 'bin/dictate'


class TranscribeTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.config = self.root / 'config/dictate'
        self.config.mkdir(parents=True)
        self.runtime = self.root / 'runtime'
        self.runtime.mkdir()
        self.env = dict(os.environ, HOME=str(self.root),
                        XDG_CONFIG_HOME=str(self.root / 'config'),
                        XDG_RUNTIME_DIR=str(self.runtime), TMPDIR=str(self.runtime),
                        PATH=str(self.bin) + ':' + os.environ['PATH'])
        # Isolate tests from any real cloud credentials and desktop settings.
        for key in list(self.env):
            if key.startswith('DICTATE_'):
                del self.env[key]
        self.stub('rbw', 'exit 1')
        self.stub('ffmpeg', '''while [ "$#" -gt 0 ]; do
  if [ "$1" = -i ]; then shift; input="$1"; fi
  output="$1"; shift
done
if [ "$output" = - ]; then
  cat "$input"
else
  cp "$input" "$output"
fi''')
        self.stub('whisper-cli', '''while [ "$1" != -f ]; do shift; done
shift; cat "$1"''')
        self.stub('curl', "echo 'Облачный текст'")
        for command in ('wl-copy', 'wl-paste', 'ydotool', 'pw-record', 'notify-send', 'paplay'):
            self.stub(command, f'touch "{self.root}/unexpected-ui"; exit 99')

    def stub(self, name, body):
        path = self.bin / name
        path.write_text('#!/bin/bash\nset -eu\n' + body + '\n')
        path.chmod(0o755)

    def recognize(self, text='Локальный текст', name='input.m4a'):
        audio = self.root / name
        audio.write_text(text)
        return subprocess.run([str(SCRIPT), 'transcribe', str(audio)],
                              env=self.env, capture_output=True, text=True, timeout=10)

    def assert_clean(self):
        self.assertEqual(list(self.runtime.iterdir()), [])
        self.assertFalse((self.root / 'unexpected-ui').exists())

    def test_missing_key_falls_back_and_explains_why(self):
        result = self.recognize()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), 'Локальный текст')
        self.assertIn('ключ Groq не настроен', result.stderr)
        self.assert_clean()

    def test_cloud_uses_same_key_and_skips_local(self):
        (self.config / 'groq.key').write_text('test-only-key')
        self.stub('whisper-cli', 'exit 99')
        result = self.recognize()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), 'Облачный текст')
        self.assert_clean()

    def test_cloud_failure_falls_back(self):
        (self.config / 'groq.key').write_text('test-only-key')
        self.stub('curl', 'exit 28')
        result = self.recognize()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), 'Локальный текст')
        self.assertIn('облако недоступно', result.stderr)
        self.assert_clean()

    def test_config_applies_to_headless_requests(self):
        (self.config / 'groq.key').write_text('test-only-key')
        (self.config / 'config').write_text('DICTATE_CLOUD=off\n')
        result = self.recognize()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), 'Локальный текст')
        self.assert_clean()

    def test_silence_skips_both_recognizers(self):
        (self.config / 'groq.key').write_text('test-only-key')
        marker = self.root / 'recognizer-called'
        self.stub('curl', f'touch "{marker}"; exit 1')
        self.stub('whisper-cli', f'touch "{marker}"; exit 1')
        self.stub('ffmpeg', 'output="${@: -1}"; if [ "$output" != - ]; then touch "$output"; fi')
        result = self.recognize()
        self.assertEqual(result.returncode, 3, result.stderr)
        self.assertEqual(result.stdout, '')
        self.assertIn('В записи тишина', result.stderr)
        self.assertFalse(marker.exists())
        self.assert_clean()

    def test_boilerplate_with_punctuation_is_discarded(self):
        result = self.recognize('«Продолжение следует…»')
        self.assertEqual(result.returncode, 3, result.stderr)
        self.assertEqual(result.stdout, '')
        self.assert_clean()

    def test_decode_failure_does_not_return_partial_text(self):
        self.stub('ffmpeg', 'exit 1')
        result = self.recognize()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, '')
        self.assertIn('Не удалось прочитать', result.stderr)
        self.assert_clean()

    def test_local_failure_does_not_return_partial_text(self):
        self.stub('whisper-cli', "echo 'Частичный текст'; exit 1")
        result = self.recognize()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, '')
        self.assert_clean()

    def test_concurrent_mobile_requests_do_not_touch_desktop_recording(self):
        desktop = self.runtime / 'dictate'
        desktop.mkdir()
        (desktop / 'rec.wav').write_text('Desktop recording in progress')
        (desktop / 'rec.pid').write_text('12345')
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            futures = [pool.submit(self.recognize, f'Запись {i}', f'{i}.m4a') for i in range(2)]
            results = [f.result() for f in futures]
        self.assertEqual([r.returncode for r in results], [0, 0])
        self.assertEqual([r.stdout.strip() for r in results], ['Запись 0', 'Запись 1'])
        self.assertEqual((desktop / 'rec.wav').read_text(), 'Desktop recording in progress')
        self.assertEqual((desktop / 'rec.pid').read_text(), '12345')
        self.assertEqual(list(self.runtime.iterdir()), [desktop])
        self.assertFalse((self.root / 'unexpected-ui').exists())


if __name__ == '__main__':
    unittest.main()
