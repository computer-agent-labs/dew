"""scripts/run-e2e.sh makes its scratch folder and throwaway profile inside DEW_E2E_SCRATCH_ROOT (default /tmp),
so a job runner can pass its own folder and remove exactly what a run made.

Run with: python3 Tests/E2E/tools/test-e2e-scratch-root.py"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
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
        check = self.text.index('[[ "$SCRATCH" == /* && -d "$SCRATCH" && -w "$SCRATCH" && -x "$SCRATCH" ]] ||')
        self.assertLess(check, self.text.index('mkdir -p "$ROOT/artifacts/e2e"'))
        self.assertLess(check, self.text.index('mkdir "$DEST"'))
        self.assertLess(check, self.text.index('mktemp -d'))
        self.assertIn('exit 2', self.text[check:self.text.index('\n', check)])

    def test_the_profile_settings_are_named_as_the_app_names_them(self):
        # The app drops a leading /private from the profile path; a root spelled /private/tmp/... must not hide them.
        self.assertEqual(self.text.count('for p in "${PROFILE#/private}" "/private${PROFILE#/private}"; do'), 2)
        self.assertNotIn('"/private$PROFILE"', self.text)

    @unittest.skipUnless(shutil.which('zsh'), 'zsh is not on this machine')
    def test_a_bad_root_stops_with_exit_2_and_makes_nothing(self):
        artifacts = SCRIPT.parents[1] / 'artifacts/e2e'
        before = set(artifacts.iterdir()) if artifacts.is_dir() else None
        with tempfile.TemporaryDirectory() as home:
            for root in [home + '/missing', 'relative-root', home + '/a-file']:
                Path(home, 'a-file').write_text('x')
                env = dict(os.environ, HOME=home, DEW_E2E_SCRATCH_ROOT=root, DEW_E2E_BACKGROUND='0')
                r = subprocess.run(['zsh', str(SCRIPT), '--app', home + '/no.app'], env=env, capture_output=True, text=True)
                with self.subTest(root=root):
                    self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
                    self.assertIn('DEW_E2E_SCRATCH_ROOT', r.stderr)
        self.assertEqual(set(artifacts.iterdir()) if artifacts.is_dir() else None, before)

    @unittest.skipUnless(shutil.which('zsh'), 'zsh is not on this machine')
    def test_the_script_still_parses(self):
        self.assertEqual(subprocess.run(['zsh', '-n', str(SCRIPT)]).returncode, 0)


if __name__ == '__main__':
    unittest.main()
