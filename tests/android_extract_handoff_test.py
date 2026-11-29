# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from pack.orch import oneclick_win as one


class Run:
    def __init__(self, out, current=None):
        self.out = out; self.calls = []
        ((current or out) / 'direct_profile.json').write_text('{"title_id":"0000000000000000"}', encoding='utf-8')
    def say(self, *args): pass
    def ev(self, *args, **kwargs): pass
    def step(self, label, action): return action()
    def sh(self, args, log, env=None):
        self.calls.append((args, log, env))
        if Path(args[1]).name == 'extract.sh':
            output = Path(args[3])
            for name in ('pkg', 'split', 's2x'): (output / name).mkdir(parents=True, exist_ok=True)
            (output / 'ok').write_text('original test fixture\n', encoding='utf-8')


class AndroidExtractHandoffTest(unittest.TestCase):
    def test_android_produces_shader_extract_before_direct_consumer(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d); current = out / 'current'; current.mkdir()
            run = Run(out, current)
            with patch.object(one, 'WIN', False), patch.object(one, 'bash_exe', return_value='bash'), patch.object(one, 'mem_gb', return_value=8):
                one.direct(run, current, 'android', 2)
            names = [Path(call[0][1]).name for call in run.calls]
            self.assertEqual(names, ['extract.sh', 'direct_lib.sh'])
            extracted = Path(run.calls[0][0][3])
            self.assertTrue((extracted / 'ok').is_file())
            self.assertEqual(run.calls[1][2]['S2A_DIRECT_EXTRACT_DIR'], one.mixed(extracted))
            self.assertFalse((current / 'extract').exists(), 'immutable input must not be edited')

    def test_android_does_not_require_apple_metal_tools(self):
        with tempfile.TemporaryDirectory() as d:
            run = Run(Path(d))
            with patch.object(one, 'WIN', True), patch.object(one, 'metal_exe', return_value=Path(d) / 'missing-metal.exe'), patch.object(one, 'prebuilt', side_effect=lambda name: Path(d) / 'dsx.dll' if name == 'dsx/dsx.dll' else None), patch.object(one, 'metal_bin', return_value=Path(d)), patch.object(one, 'bash_exe', return_value='bash'), patch.object(one, 'mem_gb', return_value=8):
                one.direct(run, Path(d), 'android', 2)
            self.assertEqual([Path(c[0][1]).name for c in run.calls], ['extract.sh', 'direct_lib.sh'])

    def test_failed_extraction_never_runs_consumer_or_cleans_prior_output(self):
        class FailedRun(Run):
            def sh(self, args, log, env=None):
                self.calls.append((args, log, env))
                raise one.Fail('original fixture extraction failure', 3)
        with tempfile.TemporaryDirectory() as d:
            out = Path(d); (out / 'direct').mkdir(); marker = out / 'direct/debug.txt'; marker.write_text('keep')
            run = FailedRun(out)
            with patch.object(one, 'WIN', False), patch.object(one, 'bash_exe', return_value='bash'), patch.object(one, 'mem_gb', return_value=8):
                with self.assertRaises(one.Fail): one.direct(run, out, 'android', 2)
            self.assertEqual(len(run.calls), 1)
            self.assertEqual(marker.read_text(), 'keep')

    def test_malformed_selected_identity_stops_before_subprocess(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d); run = Run(out)
            (out / 'direct_profile.json').write_text('{"title_id":"invalid-token"}')
            with patch.object(one, 'WIN', False), patch.object(one, 'bash_exe', return_value='bash'), patch.object(one, 'mem_gb', return_value=8):
                with self.assertRaises(one.Fail): one.direct(run, out, 'android', 2)
            self.assertEqual(run.calls, [])

    def test_selected_profile_overrides_ambient_game_and_extraction(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d); run = Run(out)
            with patch.dict(os.environ, {'DM_GAME': 'wrong-profile', 'S2A_DIRECT_EXTRACT_DIR': 'wrong-extraction'}), patch.object(one, 'WIN', False), patch.object(one, 'bash_exe', return_value='bash'), patch.object(one, 'mem_gb', return_value=8):
                one.direct(run, out, 'android', 2)
            self.assertEqual(run.calls[0][2]['DM_GAME'], '0000000000000000')
            self.assertNotEqual(run.calls[1][2]['S2A_DIRECT_EXTRACT_DIR'], 'wrong-extraction')

    def test_apple_targets_keep_existing_single_consumer_path(self):
        with tempfile.TemporaryDirectory() as d:
            run = Run(Path(d))
            with patch.object(one, 'WIN', False), patch.object(one, 'bash_exe', return_value='bash'), patch.object(one, 'mem_gb', return_value=8):
                one.direct(run, Path(d), 'ios', 2)
            self.assertEqual([Path(call[0][1]).name for call in run.calls], ['direct_lib.sh'])


if __name__ == '__main__': unittest.main()
