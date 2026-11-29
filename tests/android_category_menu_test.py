#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Test category handling in local_manager and menu."""
from pathlib import Path
import sys
import json
import tempfile
import unittest
import subprocess

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from pack.targets.android import local_manager


class TestCategoryBuildCommand(unittest.TestCase):
    """Test build_command category parameter."""

    def test_default_category_standard(self):
        cmd = local_manager.build_command('source', Path('input'), Path('out'))
        self.assertIn('oneclick_win', cmd[4])
        self.assertNotIn('--category', cmd)

    def test_category_standard_explicit(self):
        cmd = local_manager.build_command('source', Path('input'), Path('out'), category='standard')
        self.assertNotIn('--category', cmd)

    def test_category_D2_source(self):
        cmd = local_manager.build_command('source', Path('input'), Path('out'), category='D2')
        self.assertIn('--category', cmd)
        self.assertEqual(cmd[cmd.index('--category') + 1], 'D2')

    def test_category_D2_extract(self):
        cmd = local_manager.build_command('extract', Path('input'), Path('out'), category='D2')
        self.assertIn('--category', cmd)
        self.assertEqual(cmd[cmd.index('--category') + 1], 'D2')

    def test_category_D2_root(self):
        cmd = local_manager.build_command('root', Path('input'), Path('out'), category='D2')
        self.assertIn('--category', cmd)
        self.assertEqual(cmd[cmd.index('--category') + 1], 'D2')

    def test_invalid_category_raises(self):
        with self.assertRaises(ValueError) as ctx:
            local_manager.build_command('source', Path('input'), Path('out'), category='invalid')
        self.assertIn('unknown category', str(ctx.exception))


class TestCategoryRebuildProject(unittest.TestCase):
    """Test rebuild_project category handling."""

    def test_category_check_rejects_mismatch(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            project = Path(tmpdir) / 'project'
            project.mkdir()
            (project / 'build').mkdir()
            (project / 'build' / 'android-game').mkdir()
            (project / 'build' / 'android-game' / 'input').mkdir()
            (project / 'build' / 'android-game' / 'input' / 'game.properties').touch()
            (project / 'build' / 'android-game' / 'input' / 'category.json').write_text(
                json.dumps({'category': 'D2'}), encoding='utf-8'
            )
            (project / 'android' / 'gradlew.bat').parent.mkdir(parents=True, exist_ok=True)
            (project / 'android' / 'gradlew.bat').touch()

            pack = Path(tmpdir) / 'pack'
            pack.touch()
            out = Path(tmpdir) / 'out'

            with self.assertRaises(ValueError) as ctx:
                local_manager.rebuild_project(
                    project, pack, out, Path(tmpdir) / 'runtime',
                    category='standard'
                )
            self.assertIn('重新构建', str(ctx.exception))

    def test_missing_category_is_standard_and_rejects_D2(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            project=Path(tmpdir)/'project'
            (project/'build/android-game/input').mkdir(parents=True)
            (project/'build/android-game/input/game.properties').touch()
            (project/'android').mkdir();(project/'android/gradlew.bat').touch()
            with self.assertRaisesRegex(ValueError,'重新构建'):
                local_manager.rebuild_project(project,Path(tmpdir)/'pack',Path(tmpdir)/'out',Path(tmpdir)/'runtime',env={},category='D2')
            self.assertFalse((Path(tmpdir)/'out').exists())


class TestCLI(unittest.TestCase):
    def test_category_help_uses_real_module_entry(self):
        result=subprocess.run([sys.executable,'-m','pack.targets.android.local_manager','build','--help'],capture_output=True,text=True,cwd=Path(__file__).resolve().parents[1],timeout=15)
        self.assertEqual(result.returncode,0)
        self.assertIn('--category',result.stdout)
        self.assertIn('D2',result.stdout)

    def test_unknown_category_fails_at_parser(self):
        result=subprocess.run([sys.executable,'-m','pack.targets.android.local_manager','build','--input','in','--out','out','--runtime','runtime','--category','invalid'],capture_output=True,text=True,cwd=Path(__file__).resolve().parents[1],timeout=15)
        self.assertEqual(result.returncode,2)
        self.assertIn('invalid choice',result.stderr)
            # Should not error on --category itself


if __name__ == '__main__':
    unittest.main()
