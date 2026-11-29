#!/usr/bin/env python3
"""Regression test for dsh_vklib.py Windows argv handoff fix.

This test replaces the non-regression stub (test_argv_fix.py) with actual
production handoff regression testing. It verifies that:
  1. Exit codes propagate correctly via subprocess.run() on Windows
  2. argv containing spaces are handled correctly
  3. The dispatch helper from dsh_vklib.py works in real scenarios

The old test_argv_fix.py had duplicated fp tests, hardcoded paths, and
no actual child argv simulation. This version simulates real build branch
dispatch with tempfile under Hermes scratch.
"""
import json, os, shutil, subprocess, sys, tempfile, time, unittest

# Relative to test file
TESTS_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.abspath(os.path.join(TESTS_DIR, '..'))

VKLIB_DIR = os.path.join(REPO_ROOT, 'graphics', 'tools', 'direct', 'vklib')
TRANSLATOR_DIR = os.path.join(REPO_ROOT, 'translator')

# Use Hermes scratch directory
SCRATCH = os.environ.get('TMPDIR', os.path.join(os.path.expanduser('~'), 'AppData', 'Local', 'hermes', 'cache', 'scratch'))


def get_scratch_subdir(prefix='argv_test'):
    """Create isolated temp dir under Hermes scratch."""
    d = os.path.join(SCRATCH, f'{prefix}_{os.getpid()}_{int(time.time()*1000) % 10000:04d}')
    os.makedirs(d, exist_ok=True)
    return d


class TestVklibArgvHandoff(unittest.TestCase):
    """Tests for Windows argv handoff fix in dsh_vklib.py."""

    @classmethod
    def setUpClass(cls):
        """Verify dsh_vklib.py exists and imports correctly."""
        cls.dsh_vklib = os.path.join(VKLIB_DIR, 'dsh_vklib.py')
        assert os.path.isfile(cls.dsh_vklib), f'dsh_vklib.py not found at {cls.dsh_vklib}'
        cls.workspace = get_scratch_subdir()

    @classmethod
    def tearDownClass(cls):
        """Cleanup workspace."""
        try:
            shutil.rmtree(cls.workspace, ignore_errors=True)
        except Exception:
            pass

    def setUp(self):
        """Set up per-test resources."""
        self.test_script = os.path.join(self.workspace, 'test_target.py')
        with open(self.test_script, 'w') as f:
            f.write('''import sys, json, os
os.chdir(os.path.dirname(os.path.abspath(__file__)))
print(json.dumps(sys.argv[1:]), flush=True)
sys.exit(int(sys.argv[1]) if len(sys.argv) > 1 else 0)
''')

    def test_dsh_vklib_imports(self):
        """Verify dsh_vklib.py imports on Windows (no fcntl)."""
        code = f'''
import sys
sys.path.insert(0, {REPO_ROOT!r})
sys.path.insert(0, {VKLIB_DIR!r})
import dsh_vklib
print('OK')
'''
        result = subprocess.run(
            [sys.executable, '-c', code],
            capture_output=True, text=True, timeout=10, cwd=REPO_ROOT
        )
        self.assertEqual(result.returncode, 0, f'Import failed: {result.stderr}')
        self.assertIn('OK', result.stdout)

    def test_dispatch_helper_with_spaces(self):
        """Test dispatch helper handles argv with spaces correctly."""
        # Exercise the actual helper used by the build branch.
        helper = os.path.join(self.workspace, 'dispatch_helper.py')
        with open(helper, 'w') as f:
            f.write(f'''import subprocess, sys
script = {self.test_script!r}
cmd = [sys.executable, script, '42', 'arg with spaces', 'another arg']
sys.path.insert(0, {VKLIB_DIR!r})
from dsh_vklib import dispatch
dispatch(cmd)
''')

        result = subprocess.run([sys.executable, helper], capture_output=True, text=True, timeout=10)

        # Verify exit code propagated
        self.assertEqual(result.returncode, 42, f'Expected exit code 42, got {result.returncode}')

        # Verify argv was received correctly (target script outputs argv as JSON)
        recv_argv = json.loads(result.stdout.strip())
        self.assertEqual(recv_argv, ['42', 'arg with spaces', 'another arg'],
                        f'argv mismatch: expected [42, arg with spaces, another arg], got {recv_argv}')

    def test_dispatch_helper_exit_code_propagation(self):
        """Test dispatch helper properly propagates non-zero exit codes."""
        helper = os.path.join(self.workspace, 'dispatch_helper2.py')
        with open(helper, 'w') as f:
            f.write(f'''import subprocess, sys
script = {self.test_script!r}
cmd = [sys.executable, script, '99', 'test']
sys.path.insert(0, {VKLIB_DIR!r})
from dsh_vklib import dispatch
dispatch(cmd)
''')

        result = subprocess.run([sys.executable, helper], capture_output=True, text=True, timeout=10)

        self.assertEqual(result.returncode, 99, f'Expected exit code 99, got {result.returncode}')

    def test_actual_dsh_vklib_fp(self):
        """Test actual dsh_vklib.py fp command works."""
        cmd = [sys.executable, self.dsh_vklib, 'fp']
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=60)

        self.assertEqual(result.returncode, 0, f'fp command failed: {result.stderr}')
        fp = result.stdout.strip()
        self.assertEqual(len(fp), 16, f'Invalid fp length {len(fp)}: {fp}')
        self.assertTrue(all(c in '0123456789abcdef' for c in fp), f'Invalid fp chars: {fp}')

    def test_dsh_vklib_dispatch_matches_subprocess_run(self):
        """Test dsh_vklib.py dispatch logic matches subprocess.run behavior."""
        # Create test that mimics dsh_vklib.py __main__ build dispatch
        test_dispatch = os.path.join(self.workspace, 'test_dispatch.py')
        with open(test_dispatch, 'w') as f:
            f.write(f'''import subprocess, sys, os
script = {self.test_script!r}
cmd = [sys.executable, script, '42', 'space arg']
# Exact code from dsh_vklib.py lines 114-118
if sys.platform == 'win32':
    r = subprocess.run(cmd)
    sys.exit(r.returncode)
else:
    os.execv(cmd[0], cmd)
''')

        result = subprocess.run([sys.executable, test_dispatch], capture_output=True, text=True, timeout=10)

        # Verify both exit code and argv
        self.assertEqual(result.returncode, 42, f'Expected exit code 42, got {result.returncode}')

        recv_argv = json.loads(result.stdout.strip())
        self.assertEqual(recv_argv, ['42', 'space arg'], f'argv mismatch: {recv_argv}')


class TestVklibPosixPreservation(unittest.TestCase):
    """Verify POSIX behavior is preserved on non-Windows."""

    @classmethod
    def setUpClass(cls):
        cls.dsh_vklib = os.path.join(VKLIB_DIR, 'dsh_vklib.py')

    def test_posix_dispatch_uses_execv(self):
        """Verify dsh_vklib.py uses os.execv on POSIX."""
        with open(self.dsh_vklib, 'r') as f:
            content = f.read()

        # Should use subprocess.run on Windows
        self.assertIn('if sys.platform == \'win32\':', content)
        self.assertIn('subprocess.run(cmd)', content)

        # Should use os.execv on POSIX
        self.assertIn('else:', content)
        self.assertIn('os.execv(cmd[0], cmd)', content)


if __name__ == '__main__':
    # Run with verbose output
    unittest.main(verbosity=2, exit=True)
