# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
import sys
import tempfile
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))


class LocalManagerTest(unittest.TestCase):
    def test_main_menu_build_uses_official_android_target_without_auto_install(self):
        from pack.targets.android import local_manager as m
        cmd = m.build_command('source', 'C:/input with spaces', 'E:/output', dirty=True)
        self.assertIn('pack.orch.oneclick_win', cmd)
        self.assertEqual(cmd[cmd.index('--target') + 1], 'android')
        self.assertNotIn('--install-serial', cmd)
        self.assertIn('--allow-dirty-sources', cmd)
    def test_register_rejects_mismatched_apk_identity(self):
        from pack.targets.android import local_manager as m
        from unittest.mock import patch
        import json
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            apk = root / 'game.apk'; apk.write_bytes(b'original fixture')
            (root / 'game-build-artifact.json').write_text(json.dumps({'apk': {'sha256': 'wrong'}}))
            (root / 'manifest.json').write_text('{}')
            with patch.object(m.windows_build, 'verify_apk_runtime'):
                with self.assertRaisesRegex(ValueError, '身份'):
                    m.register_release(apk, root, root / 'registry.json')
            self.assertFalse((root / 'registry.json').exists())

    def test_refresh_only_resources_cannot_be_registered_as_complete_delivery(self):
        from pack.targets.android import local_manager as m
        from unittest.mock import patch
        import hashlib
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); apk = root / 'game.apk'; apk.write_bytes(b'fixture')
            index = 'romfs/data.bin\t5\t' + '0' * 64 + '\n'
            (root / 'index.tsv').write_bytes(index.encode('utf-8'))
            digest = hashlib.sha256(index.encode()).hexdigest()
            m.write_json(root / 'manifest.json', {'index_sha256': digest, 'files': 1, 'total': 5})
            m.write_json(root / 'game-build-artifact.json', {'apk': {'sha256': m.sha256(apk)}, 'contentRoot': 'sha256-' + digest})
            with patch.object(m.windows_build, 'verify_apk_runtime'):
                with self.assertRaisesRegex(ValueError, '完整'):
                    m.register_release(apk, root, root / 'registry.json')

    def test_cli_preserves_failed_build_exit_code_without_registering(self):
        from pack.targets.android import local_manager as m
        from unittest.mock import patch
        import io
        from contextlib import redirect_stdout
        with tempfile.TemporaryDirectory() as d:
            registry = Path(d) / 'registry.json'
            with patch.object(m, 'state_home', return_value=Path(d)), patch.object(m.windows_build, 'verify_runtime_payload'), patch.object(m, 'build_command', return_value=[sys.executable, '-c', 'raise SystemExit(7)']), redirect_stdout(io.StringIO()):
                code = m.main(['--registry', str(registry), 'build', '--kind', 'root', '--input', d, '--out', d, '--runtime', d])
            self.assertEqual(code, 7)
            self.assertFalse(registry.exists())

    def test_cli_registers_the_exact_successful_child_result(self):
        from pack.targets.android import local_manager as m
        from unittest.mock import patch
        import io
        from contextlib import redirect_stdout
        with tempfile.TemporaryDirectory() as d:
            registry = Path(d) / 'registry.json'
            command = [sys.executable, '-c', 'print(\'{"apk":"fixture.apk","resources":"fixture-resources"}\')']
            with patch.object(m, 'state_home', return_value=Path(d)), patch.object(m.windows_build, 'verify_runtime_payload'), patch.object(m, 'build_command', return_value=command), patch.object(m, 'register_release') as register, redirect_stdout(io.StringIO()):
                code = m.main(['--registry', str(registry), 'build', '--kind', 'root', '--input', d, '--out', d, '--runtime', d])
            self.assertEqual(code, 0)
            register.assert_called_once_with('fixture.apk', 'fixture-resources', registry)

    def test_native_git_bash_selection_keeps_git_out_of_ephemeral_scratch(self):
        from pack.targets.android import local_manager as m
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); bash = root / 'usr/bin/bash.exe'; git = root / 'cmd/git.exe'
            for p in (bash, git): p.parent.mkdir(parents=True, exist_ok=True); p.write_bytes(b'fixture')
            with patch.object(m.subprocess, 'run'):
                env = m.native_environment({'PATH': 'original'}, bash)
            self.assertEqual(env['S2A_GIT'], str(git.resolve()))
            self.assertIn(str(git.parent), env['PATH'])

    def test_aapt2_utf8_labels_do_not_depend_on_windows_codepage(self):
        from pack.targets.android import local_manager as m
        from unittest.mock import patch
        import importlib
        import os
        import subprocess
        tools = Path(__file__).resolve().parents[1] / 'android/tools'
        sys.path.insert(0, str(tools))
        try: game = importlib.import_module('game_apk')
        finally: sys.path.pop(0)
        original = subprocess.run
        payload = "package: name='org.example.fixture' versionCode='1'\napplication-label:'\u4e81'\n"
        def fixture(*args, **kwargs):
            return original([sys.executable, '-c', 'import sys;sys.stdout.buffer.write(' + repr(payload.encode('utf-8')) + ')'],
                            capture_output=True, text=True, encoding=kwargs.get('encoding', 'cp1252'), timeout=30)
        with tempfile.TemporaryDirectory() as d:
            sdk = Path(d); tool = sdk / 'build-tools/36.0.0' / ('aapt2.exe' if os.name == 'nt' else 'aapt2')
            tool.parent.mkdir(parents=True); tool.write_bytes(b'fixture marker')
            with patch.dict(os.environ, {'ANDROID_HOME': str(sdk)}), patch.object(game.subprocess, 'run', side_effect=fixture):
                self.assertEqual(game.apk_identity('fixture.apk'), ('org.example.fixture', 1, False))

    def test_tool_profile_reaches_children_without_storing_credentials(self):
        from pack.targets.android import local_manager as m
        import os
        with tempfile.TemporaryDirectory() as d:
            profile = Path(d) / 'tools.json'
            interpreter = Path(d) / 'python.exe'; interpreter.write_bytes(b'fixture marker')
            m.write_json(profile, {'schema': 's2a-local-tools-v1', 'pythonExecutable': str(interpreter), 'pathEntries': [d], 'variables': {'S2A_REWRITER_DEPS': d, 'CMAKE_GENERATOR': 'NMake Makefiles'}})
            env = m.native_environment({'PATH': 'original', 'S2A_KEYS': 'opaque-original'}, profile=profile)
            self.assertEqual(env.get('S2A_PYTHON'), str(interpreter.resolve()))
            self.assertEqual(env['S2A_REWRITER_DEPS'], d)
            self.assertTrue(env['PATH'].startswith(d + os.pathsep))
            self.assertEqual(env['S2A_KEYS'], 'opaque-original')
            m.write_json(profile, {'schema': 's2a-local-tools-v1', 'variables': {'S2A_KEYS': 'must-not-be-saved'}})
            with self.assertRaises(ValueError):
                m.native_environment({}, profile=profile)

    def test_cli_uses_configured_dependency_python_and_preserves_its_exit(self):
        from pack.targets.android import local_manager as m
        from unittest.mock import patch, Mock
        import io
        from contextlib import redirect_stdout
        with tempfile.TemporaryDirectory() as d:
            interpreter = Path(d) / 'python.exe'; interpreter.write_bytes(b'fixture marker')
            m.write_json(Path(d) / 'tool-environment.json', {'schema': 's2a-local-tools-v1', 'pythonExecutable': str(interpreter), 'variables': {}})
            with patch.object(m, 'state_home', return_value=Path(d)), patch.object(m.windows_build, 'verify_runtime_payload'), patch.object(m, 'build_command', return_value=[sys.executable, '-c', 'raise SystemExit(7)']), patch.object(m.subprocess, 'run', return_value=Mock(returncode=19)) as call, redirect_stdout(io.StringIO()):
                code = m.main(['build', '--kind', 'root', '--input', d, '--out', d, '--runtime', d])
            self.assertEqual(code, 19)
            self.assertEqual(Path(call.call_args.args[0][0]), interpreter.resolve())
            self.assertIn('pack.targets.android.local_manager', call.call_args.args[0])

    def test_host_tool_path_is_deduplicated_before_cmd_children(self):
        from pack.targets.android import local_manager as m
        import os
        with tempfile.TemporaryDirectory() as d:
            profile = Path(d) / 'tools.json'
            m.write_json(profile, {'schema': 's2a-local-tools-v1', 'variables': {}, 'pathEntries': ['same-bin', 'other-bin']})
            env = m.native_environment({'PATH': os.pathsep.join(['same-bin', 'same-bin'])}, profile=profile)
            self.assertEqual(env['PATH'].split(os.pathsep).count('same-bin'), 1)

    def test_host_tools_configuration_reaches_build_children_without_global_changes(self):
        from pack.targets.android import local_manager as m
        with tempfile.TemporaryDirectory() as d:
            config = Path(d) / 'host-tools.json'
            m.write_json(config, {'schema': 's2a-local-tools-v1', 'variables': {'S2A_REWRITER_DEPS': 'fixed-deps'}, 'pathEntries': ['fixed-bin']})
            original = {'PATH': 'old-path', 'S2A_KEYS': 'private-existing-value'}
            env = m.native_environment(original, profile=config)
            self.assertEqual(env['S2A_REWRITER_DEPS'], 'fixed-deps')
            self.assertTrue(env['PATH'].startswith('fixed-bin'))
            self.assertEqual(original['PATH'], 'old-path')
            self.assertEqual(env['S2A_KEYS'], original['S2A_KEYS'])

    def test_project_rebuild_command_requires_source_pack_and_runtime(self):
        from pack.targets.android import local_manager as m
        with tempfile.TemporaryDirectory() as d:
            with self.assertRaisesRegex(ValueError, '单游戏工程'):
                m.rebuild_project(Path(d), Path(d), Path(d) / 'out', Path(d), False)

    def test_oneclick_android_packages_product_root_with_direct_library(self):
        from pack.orch import oneclick_win as one
        from pack.targets.android import package
        from unittest.mock import patch, Mock
        from contextlib import ExitStack
        import types
        import io
        with tempfile.TemporaryDirectory() as d, ExitStack() as stack:
            work = Path(d) / 'product'
            run = Mock(); run.out = Path(d)
            run.step.side_effect = lambda label, action: action()
            stack.enter_context(patch.object(one, 'WIN', False))
            for name, result in [('env_items', []), ('Run', run), ('work_temp', None),
                                 ('share_walk_dir', None), ('from_extract', ('extract', '0' * 16, 'source')),
                                 ('stages', Path(d) / 'refresh'), ('direct', 'library'), ('product', work),
                                 ('sub_programs', None)]:
                stack.enter_context(patch.object(one, name, return_value=result))
            build = Mock(return_value={'apk': 'game.apk', 'resources': 'resources'})
            stack.enter_context(patch.dict(sys.modules, {'package': types.SimpleNamespace(package=build)}))
            stack.enter_context(patch.object(package, 'package', build))
            stack.enter_context(patch.object(sys, 'stdout', io.StringIO()))
            code = one.main(['--target', 'android', '--from-extract', 'extract', '--out', d])
            self.assertEqual(code, 0)
            self.assertEqual(build.call_args.args[0], str(work))

    def test_device_observation_does_not_imply_compatibility(self):
        from pack.targets.android import local_manager as m
        import json
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); registry = root / 'registry.json'
            m.write_json(registry, {'releases': {'a' * 64: {}}, 'devices': {}, 'tests': []})
            log = root / 'sample.log'
            log.write_text('01-01 00:00:01.000  123  123 I S2Arm: Game startup accepted: fixture\n', encoding='utf-8')
            record = m.record_device_test(registry, 'a' * 64, {'serial': 'fixture', 'model': 'test'}, log)
            self.assertEqual(record['status'], 'startup-only')
            self.assertNotIn('compatible', record)
            log.write_text('01-01 00:00:01.000  123  123 I S2Arm: Game startup accepted: fixture\n01-01 00:00:02.000  123  234 I S2Arm: nvk present: 分时：5.0 秒上屏 150 帧（每秒 30.0）\n', encoding='utf-8')
            record = m.record_device_test(registry, 'a' * 64, {'serial': 'fixture', 'model': 'test'}, log)
            self.assertEqual(record['status'], 'first-frame-only')
            self.assertEqual(record['fpsWindows'], [30.0])


if __name__ == '__main__':
    unittest.main()
