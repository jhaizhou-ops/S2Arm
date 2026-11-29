# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
import os
from pathlib import Path
import sys
import tempfile
import unittest
import venv
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from pack.orch import oneclick_win


class PythonDependencyCheckTest(unittest.TestCase):
    def test_empty_build_interpreter_cannot_pass_dependency_preflight(self):
        with tempfile.TemporaryDirectory() as d:
            venv.EnvBuilder(with_pip=False).create(d)
            executable = Path(d) / ('Scripts/python.exe' if os.name == 'nt' else 'bin/python')
            ok, message = oneclick_win.python_dependencies(executable)
            self.assertFalse(ok)
            self.assertIn('capstone', message)
            self.assertIn('lz4', message)


if __name__ == '__main__':
    unittest.main()
