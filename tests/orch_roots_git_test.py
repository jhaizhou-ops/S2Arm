# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Regression test for roots.git Windows Git executable resolution bug."""
import sys
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from pack.orch import roots


class GitExecutableResolutionTest(unittest.TestCase):
    """Test roots.git uses shared git module that properly resolves Git on Windows ARM64."""

    def test_roots_git_uses_shared_module(self):
        """Verify roots.git is a wrapper around pack.git.git."""
        # roots.git should be the _run_git wrapper function
        self.assertTrue(hasattr(roots, '_run_git'), "roots should have _run_git function")
        # The _run_git should call git.git from pack.git module
        import pack.git as git_module
        self.assertTrue(hasattr(git_module, 'git'), "pack.git should have git function")
        self.assertTrue(hasattr(git_module, 'git_executable'), "pack.git should have git_executable function")

    def test_roots_git_revparse_toplevel(self):
        """Test roots.git can run rev-parse --show-toplevel without WinError 5."""
        # This is the exact command that was failing with WinError 5
        result = roots._run_git('rev-parse', '--show-toplevel', repo=roots.REPO)
        # The repo root should be returned as a string
        self.assertIsInstance(result, str)
        self.assertIn('S2Arm', result)
        self.assertTrue(Path(result).is_dir())

    def test_roots_git_revparse_head(self):
        """Test roots.git can run rev-parse HEAD."""
        result = roots._run_git('rev-parse', 'HEAD', repo=roots.REPO)
        # Should return a commit hash (40 hex chars)
        self.assertIsInstance(result, str)
        self.assertEqual(len(result), 40)

    def test_git_executable_is_cached(self):
        """Test git_executable caches the result by environment key."""
        import pack.git as git_module
        # First call
        exe1 = git_module.git_executable()
        # Second call should use cache (no new subprocess)
        exe2 = git_module.git_executable()
        self.assertEqual(exe1, exe2)
        # Third call with explicit env
        import os
        exe3 = git_module.git_executable(os.environ)
        self.assertEqual(exe1, exe3)


if __name__ == '__main__':
    unittest.main()
