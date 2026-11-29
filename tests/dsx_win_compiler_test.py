import importlib.util
import os
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
module_path = ROOT / "graphics/dsx/dsx_win.py"
spec = importlib.util.spec_from_file_location("s2a_dsx_win_test", module_path)
ds_win = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ds_win)


class DsXCompilerRunnerTest(unittest.TestCase):
    @unittest.skipUnless(os.name == "nt", "requires the Windows command processor")
    def test_batch_compiler_wrapper_receives_quoted_arguments(self):
        with tempfile.TemporaryDirectory(prefix="dsx compiler test ") as temp:
            wrapper = Path(temp) / "fake compiler.cmd"
            wrapper.write_text(
                '@echo off\r\n'
                'echo ARG1=%~1\r\n'
                'echo ARG2=%~2\r\n'
                'echo ARG3=%~3\r\n'
                'if "%~1"=="probe-arg" if "%~2"=="two words" exit /b 0\r\n'
                'exit /b 23\r\n',
                encoding="ascii",
            )
            runner = getattr(ds_win, "run_compiler", None)
            self.assertTrue(callable(runner), "run_compiler must execute Windows batch compiler wrappers")
            result = runner([str(wrapper), "probe-arg", "two words"], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, (result.stdout, result.stderr))


if __name__ == "__main__":
    unittest.main()
