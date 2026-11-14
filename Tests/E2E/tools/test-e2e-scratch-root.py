"""scripts/run-e2e.sh makes its scratch folder and throwaway profile inside DEW_E2E_SCRATCH_ROOT (default /tmp),
so a job runner can pass its own folder and remove exactly what a run made.

Run with: python3 Tests/E2E/tools/test-e2e-scratch-root.py"""
from pathlib import Path
import re
import shutil
import subprocess
import unittest

SCRIPT = Path(__file__).resolve().parents[3] / 'scripts/run-e2e.sh'


class ScratchRoot(unittest.TestCase):
    def setUp(self):
        self.text = SCRIPT.read_text()

    def test_every_scratch_folder_is_made_inside_the_root(self):
        made = re.findall(r'mktemp -d (\S+)', self.text)
        self.assertEqual(sorted(made), ['"$SCRATCH/dew-e2e-$TS-XXXX")"', '"$SCRATCH/dew-e2e-profile-$TS-XXXX")"',
                                        '"$SCRATCH/dew-e2e-real-$TS-XXXX")"'])

    def test_the_default_is_tmp_and_a_bad_root_stops_before_anything_is_made(self):
        self.assertIn('SCRATCH="${DEW_E2E_SCRATCH_ROOT:-/tmp}"', self.text)
        check = self.text.index('[[ -d "$SCRATCH" && -w "$SCRATCH" ]] ||')
        self.assertLess(check, self.text.index('mkdir -p "$ROOT/artifacts/e2e"'))
        self.assertLess(check, self.text.index('mkdir "$DEST"'))
        self.assertLess(check, self.text.index('mktemp -d'))
        self.assertIn('exit 2', self.text[check:self.text.index('\n', check)])

    @unittest.skipUnless(shutil.which('zsh'), 'zsh is not on this machine')
    def test_the_script_still_parses(self):
        self.assertEqual(subprocess.run(['zsh', '-n', str(SCRIPT)]).returncode, 0)


if __name__ == '__main__':
    unittest.main()
