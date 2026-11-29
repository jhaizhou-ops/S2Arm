"""Exercise data patches through the real native CLI, using synthetic NSO only."""
import ast
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import struct

ROOT = Path(__file__).resolve().parents[1]


def write_fixture(path):
    # Reuse the established unwind-valid fixture without importing its CLI runner.
    tree = ast.parse((ROOT / 'tests/rewriter_table_open_test.py').read_text('utf-8'))
    function = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == 'write_nso')
    scope = {'struct': struct}
    exec(compile(ast.Module(body=[function], type_ignores=[]), '<synthetic-nso-fixture>', 'exec'), scope)
    scope['write_nso'](path)


class DataPatchTest(unittest.TestCase):
    def test_unaligned_data_bytes_are_patched_by_real_cli(self):
        cli = os.environ.get('S2A_TEST_REWRITER_CLI')
        self.assertTrue(cli and Path(cli).is_file(), 'provide the real native CLI')
        with tempfile.TemporaryDirectory(prefix='data-patch-') as temporary:
            root = Path(temporary)
            nso = root / 'main'
            write_fixture(nso)
            raw = nso.read_bytes()
            bid = raw[0x40:0x50].hex()
            payload = b'offline-default\x00'
            offset = 0x1301
            patch = root / 'patch.tsv'
            patch.write_text(f'build {bid}\n[data]\nmain {offset:x} orig={bytes(len(payload)).hex()} new={payload.hex()}\n', encoding='utf-8')
            out = root / 'out'
            out.mkdir()
            env = {k: v for k, v in os.environ.items() if not k.startswith('S2A_')}
            env.update(S2A_TARGET='android', S2A_CODE_PATCH=str(patch), S2A_CODE_BUILD=bid)
            result = subprocess.run([cli, str(nso), str(out), 'main'], env=env, capture_output=True, timeout=40)
            self.assertEqual(result.returncode, 0, 'native CLI must complete')
            product = (out / 'main.patched.bin').read_bytes()
            self.assertEqual(product[offset:offset + len(payload)], payload)
            report = (out / 'main.code_patch.tsv').read_text('utf-8')
            self.assertIn('已打', report)
            self.assertNotIn('跳过', report)
            self.assertEqual(nso.read_bytes(), raw, 'source must remain immutable')


if __name__ == '__main__':
    unittest.main()
