#!/usr/bin/env python3
"""Windows ARM64 locking semantics test for xlock.held (used by dsh_vklib.py).
Tests: (1) import works on Windows, (2) lock is released on exit, (3) concurrent processes exclude,
       (4) exception exit releases lock. Uses relative root, isolated subprocess runpy, and
       genuine overlapping lock holders with readiness handshake and bounded timeouts/cleanup.
"""
import os, subprocess, sys, tempfile, time, unittest

# Relative to this test file's parent directory
TESTS_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.abspath(os.path.join(TESTS_DIR, '..'))

VKLIB_DIR = os.path.join(REPO_ROOT, 'graphics', 'tools', 'direct', 'vklib')
TRANSLATOR_DIR = os.path.join(REPO_ROOT, 'translator')


def run_subprocess(code, env=None, timeout=30):
    """Run code in isolated subprocess, return CompletedProcess."""
    return subprocess.run(
        [sys.executable, '-I', '-B', '-c', code],
        capture_output=True,
        text=True,
        cwd=REPO_ROOT,
        env=env,
        timeout=timeout
    )


class TestXlockLocking(unittest.TestCase):

    def test_import_works(self):
        """Verify xlock import works on Windows (no fcntl)."""
        script = os.path.join(VKLIB_DIR, 'dsh_vklib.py')
        code = f"import runpy; runpy.run_path({script!r}); print('import: OK')"
        result = run_subprocess(code)
        self.assertEqual(result.returncode, 0, f"Import failed:\n{result.stdout}\n{result.stderr}")
        self.assertIn('import: OK', result.stdout)

    def test_lock_released_on_normal_exit(self):
        """Verify lock is released when context exits normally."""
        with tempfile.NamedTemporaryFile(mode='w', delete=False, suffix='.lock') as lf:
            lock_path = lf.name
        try:
            translator_path = TRANSLATOR_DIR.replace('\\', '/')
            code = f"""
import sys
sys.path.insert(0, r'{translator_path}')
import xlock

lock_path = r'{lock_path}'

# First holder
with xlock.held(lock_path):
    print('acquired_first')
# Second holder should acquire immediately after first exits
with xlock.held(lock_path):
    print('acquired_second')
print('done')
"""
            result = run_subprocess(code, timeout=10)
            self.assertEqual(result.returncode, 0, f"Lock test failed:\n{result.stdout}\n{result.stderr}")
            self.assertIn('acquired_first', result.stdout)
            self.assertIn('acquired_second', result.stdout)
            self.assertIn('done', result.stdout)
        finally:
            if os.path.exists(lock_path):
                os.unlink(lock_path)

    def test_concurrent_exclusion(self):
        """Verify two concurrent processes exclude each other (overlap test with handshake)."""
        import runpy
        from pathlib import Path
        script = os.path.join(VKLIB_DIR, 'dsh_vklib.py')
        held = runpy.run_path(script)['xlock'].held
        with tempfile.TemporaryDirectory() as tmp:
            lock, ready, entered = (Path(tmp) / n for n in ('lock', 'ready', 'entered'))
            code = """import runpy,sys
from pathlib import Path
held = runpy.run_path(sys.argv[1])['xlock'].held
lock,ready,entered = map(Path,sys.argv[2:])
ready.touch()
with held(lock): entered.touch()
"""
            proc = None
            try:
                with self.assertRaisesRegex(ValueError, 'deliberate exit'):
                    with held(lock):
                        proc = subprocess.Popen([sys.executable, '-I', '-B', '-c', code,
                                                 script, str(lock), str(ready), str(entered)])
                        deadline = time.monotonic() + 10
                        while not ready.exists():
                            self.assertIsNone(proc.poll())
                            self.assertLess(time.monotonic(), deadline)
                            time.sleep(.02)
                        with self.assertRaises(subprocess.TimeoutExpired):
                            proc.wait(timeout=.75)
                        self.assertFalse(entered.exists())
                        raise ValueError('deliberate exit')
                self.assertEqual(proc.wait(timeout=10), 0)
                self.assertTrue(entered.exists())
            finally:
                if proc is not None and proc.poll() is None:
                    proc.kill()
                    proc.wait(timeout=5)

    def test_exception_exit_releases_lock(self):
        """Verify lock is released when an exception occurs inside context."""
        with tempfile.NamedTemporaryFile(mode='w', delete=False, suffix='.lock') as lf:
            lock_path = lf.name
        try:
            translator_path = TRANSLATOR_DIR.replace('\\', '/')

            # First, hold the lock and raise exception
            code_hold_exception = f"""
import sys
sys.path.insert(0, r'{translator_path}')
import xlock

lock_path = r'{lock_path}'
try:
    with xlock.held(lock_path):
        print('acquired')
        raise ValueError('test exception')
except ValueError:
    print('exception_caught')
"""

            result = run_subprocess(code_hold_exception, timeout=10)
            self.assertEqual(result.returncode, 0, f"Exception test failed:\n{result.stdout}\n{result.stderr}")
            self.assertIn('acquired', result.stdout)
            self.assertIn('exception_caught', result.stdout)

            # Now verify lock is released by trying to acquire in new process
            code_reacquire = f"""
import sys
sys.path.insert(0, r'{translator_path}')
import xlock

lock_path = r'{lock_path}'
with xlock.held(lock_path):
    print('reacquired_successfully')
"""

            result = run_subprocess(code_reacquire, timeout=10)
            self.assertEqual(result.returncode, 0, f"Lock not released after exception:\n{result.stdout}\n{result.stderr}")
            self.assertIn('reacquired_successfully', result.stdout)
        finally:
            if os.path.exists(lock_path):
                os.unlink(lock_path)


if __name__ == '__main__':
    if sys.platform != 'win32':
        print('Note: running on non-Windows, but testing Windows-compatible xlock semantics')
    # Run with verbose output, nonzero exit on failure
    unittest.main(verbosity=2, exit=True)
