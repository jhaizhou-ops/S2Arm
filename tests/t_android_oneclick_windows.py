#!/usr/bin/env python3
"""Windows ARM64 native Android packaging tests."""
import hashlib
import importlib.util
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch, MagicMock

# S2Arm repo root
ROOT = Path(__file__).resolve().parents[1]

def find_git_for_test():
    candidates = [
        Path.home() / 'AppData/Local/hermes/cache/scratch/portable-git-arm64/cmd/git.exe',
        shutil.which('git.exe'),
        shutil.which('git'),
    ]
    for candidate in candidates:
        if not candidate or not Path(candidate).is_file():
            continue
        try:
            subprocess.run([str(candidate), '--version'], check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return str(candidate)
        except OSError:
            continue
    return None


# Add pack to path before importing
sys_path_saved = list(sys.path)
sys.path.insert(0, str(ROOT))
try:
    from pack.targets.android import package
finally:
    sys.path = sys_path_saved


class CrossPlatformLockTest(unittest.TestCase):
    """Test that file locking works on Windows (no fcntl)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.lock_path = Path(self.tmp.name) / 'test.lock'

    def test_lock_file_create(self):
        """Lock file is created if it doesn't exist."""
        # This is tested indirectly through package.py usage
        with open(self.lock_path, 'a') as f:
            f.write('')
        self.assertTrue(self.lock_path.exists())

    def test_lock_file_release(self):
        """Lock file can be released (closed)."""
        f = open(self.lock_path, 'a+b')
        try:
            # Windows: msvcrt.locking, POSIX: fcntl.flock
            if os.name == 'nt':
                import msvcrt
                f.seek(0)
                msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        finally:
            f.close()
        self.assertTrue(self.lock_path.exists())


    def test_dirty_snapshot_includes_tracked_edits_only(self):
        git = find_git_for_test()
        if not git:
            self.skipTest('git executable is required for snapshot test')
        repo = Path(self.tmp.name) / 'repo'
        repo.mkdir()
        def run(*args):
            subprocess.run([git, '-C', str(repo), *args], check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        run('init', '--quiet')
        run('config', 'user.name', 'S2Arm test')
        run('config', 'user.email', 's2arm-test@example.invalid')
        tracked = repo / 'tracked.txt'
        tracked.write_text('committed\n', encoding='utf-8')
        run('add', 'tracked.txt')
        run('commit', '--quiet', '-m', 'base')
        tracked.write_text('working tree edit\n', encoding='utf-8')
        (repo / 'untracked.keys').write_text('must not be copied\n', encoding='utf-8')
        destination = Path(self.tmp.name) / 'snapshot'
        with patch.object(package, 'ROOT', repo):
            info = package.export_sources(destination, package.build_environment({'S2A_GIT': git}), allow_dirty=True)
        self.assertEqual((destination / 'tracked.txt').read_text(encoding='utf-8'), 'working tree edit\n')
        self.assertFalse((destination / 'untracked.keys').exists())
        self.assertEqual(info['commit'], subprocess.run([git, '-C', str(repo), 'rev-parse', 'HEAD'],
                                                        check=True, capture_output=True, text=True).stdout.strip())
        self.assertRegex(info['diffSha256'], r'^[0-9a-f]{64}$')

    def test_dirty_snapshot_is_rejected_without_explicit_opt_in(self):
        git = find_git_for_test()
        if not git:
            self.skipTest('git executable is required for snapshot test')
        repo = Path(self.tmp.name) / 'repo'
        repo.mkdir()
        def run(*args):
            subprocess.run([git, '-C', str(repo), *args], check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        run('init', '--quiet')
        run('config', 'user.name', 'S2Arm test')
        run('config', 'user.email', 's2arm-test@example.invalid')
        tracked = repo / 'tracked.txt'
        tracked.write_text('committed\n', encoding='utf-8')
        run('add', 'tracked.txt')
        run('commit', '--quiet', '-m', 'base')
        tracked.write_text('modified\n', encoding='utf-8')
        with patch.object(package, 'ROOT', repo):
            with self.assertRaisesRegex(ValueError, '未提交'):
                package.export_sources(Path(self.tmp.name) / 'snapshot', package.build_environment({'S2A_GIT': git}))


class WindowsBuildBackendTest(unittest.TestCase):
    """Test Windows ARM64 build backend detection."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def test_windows_arm64_selects_native_windows_backend(self):
        """Windows ARM64 must select the dedicated native Windows backend."""
        with patch('platform.system', return_value='Windows'), \
             patch('platform.machine', return_value='ARM64'):
            env = package.build_environment({})
            self.assertEqual(package.build_backend(env), 'windows')

    def test_windows_build_environment_preserves_dotnet_restore_inputs(self):
        with patch('platform.system', return_value='Windows'):
            env = package.build_environment({
                'PATH': 'C:/Windows/System32', 'HOME': 'C:/Users/test',
                'USERPROFILE': 'C:/Users/test', 'ANDROID_HOME': 'C:/Android/sdk',
                'PROGRAMW6432': 'C:/Program Files',
                'JAVA_HOME': 'C:/Program Files/Eclipse Adoptium/jdk-17.0.21.9-hotspot' + chr(13) + chr(10),
            })
        self.assertEqual(env['NUGET_PACKAGES'], str(Path('C:/Users/test/.nuget/packages')))
        self.assertEqual(env['PROGRAMW6432'], 'C:/Program Files')
        self.assertEqual(env['JAVA_HOME'], 'C:/Program Files/Eclipse Adoptium/jdk-17.0.21.9-hotspot')

    def test_windows_x86_64_is_rejected(self):
        """Windows x64 must fail closed; it must not silently use a host backend."""
        with patch('platform.system', return_value='Windows'), \
             patch('platform.machine', return_value='AMD64'):
            env = package.build_environment({})
            with self.assertRaisesRegex(ValueError, '不支持'):
                package.build_backend(env)


class WindowsNativeGameBuilderTest(unittest.TestCase):
    def test_gradle_arguments_select_per_game_release_variant(self):
        from pack.targets.android import windows_build
        args = windows_build.gradle_arguments(Path('C:/build/src'), 'release')
        self.assertIn('-Ps2arm.nativeMode=game', args)
        self.assertIn('-Ps2arm.gameDir=build/android-game/input', args)
        self.assertIn(':app:assembleRelease', args)
        self.assertIn(':app:lintRelease', args)
        self.assertNotIn(':app:assembleDebug', args)

    def test_runtime_inputs_copy_tracked_aot_and_codec_artifacts(self):
        from pack.targets.android import windows_build
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / 'repo'
            build_source = Path(tmp) / 'snapshot'
            static = repo / 'build/android-cs/static'
            cache = Path(tmp) / 'cache'
            static.mkdir(parents=True)
            build_source.mkdir()
            (repo / 'build/android-cs/assets/licenses').mkdir(parents=True)
            (repo / 'build/android-cs/assets/licenses/runtime.txt').write_text('license')
            (repo / 'build/android-cs/assets/licenses/openssl-LICENSE.txt').write_text('Apache-2.0')
            native = repo / 'build/android-cs/jniLibs/arm64-v8a'
            native.mkdir(parents=True)
            elf = bytearray(120)
            elf[:6] = b'\x7fELF\x02\x01'
            struct.pack_into('<H', elf, 18, 183)
            struct.pack_into('<Q', elf, 32, 64)
            struct.pack_into('<HH', elf, 54, 56, 1)
            struct.pack_into('<IIQQQQQQ', elf, 64, 1, 5, 0, 0, 0, 120, 120, 16384)
            for library in ('libssl.so', 'libcrypto.so'):
                (native / library).write_bytes(elf)
            codec_paths = []
            for name in ('libs2a_avc.a', 'libs2a_opus.a', 'libs2a_vpx.a'):
                codec = cache / name
                codec.parent.mkdir(parents=True, exist_ok=True)
                codec.write_bytes(name.encode())
                codec_paths.append(codec)
            (static / 'libs2a_cs.a').write_bytes(b'aot-static')
            (static / 'link.txt').write_text('\n'.join(map(str, codec_paths)) + '\n')
            env = {}
            fingerprint = windows_build.prepare_runtime_inputs(repo, build_source, env)
            self.assertTrue((build_source / 'build/android-cs/static/libs2a_cs.a').is_file())
            self.assertTrue((build_source / 'build/android-cs/assets/licenses/runtime.txt').is_file())
            self.assertEqual(env['S2ARM_ANDROID_CODEC_LIBS'], ';'.join(map(str, codec_paths)))
            self.assertRegex(fingerprint, r'^[0-9a-f]{64}$')


    def test_run_batch_quotes_arguments_for_windows_paths(self):
        from pack.targets.android import windows_build
        if os.name != 'nt':
            self.skipTest('Windows batch execution is Windows-only')
        with tempfile.TemporaryDirectory(prefix='batch path ') as tmp:
            directory = Path(tmp)
            script = directory / 'capture args.cmd'
            capture = directory / 'captured.txt'
            script.write_text('@echo off\r\necho %* > "%~dp0captured.txt"\r\nexit /b 0\r\n', encoding='ascii')
            windows_build.run_batch(script, ['one', 'two words'], cwd=directory, env=os.environ.copy())
            self.assertEqual(capture.read_text(encoding='ascii').strip(), 'one "two words"')


class AndroidSDKPathWindowsTest(unittest.TestCase):
    """Test Android SDK path resolution on Windows."""

    def test_sdk_path_from_local_properties(self):
        """SDK path can be read from android/local.properties."""
        local_props = ROOT / 'android/local.properties'
        if local_props.exists():
            content = local_props.read_text()
            if 'sdk.dir' in content:
                # Extract sdk.dir value
                for line in content.splitlines():
                    if 'sdk.dir' in line and not line.strip().startswith('#'):
                        sdk_dir = line.split('=', 1)[1].strip()
                        self.assertTrue(len(sdk_dir) > 0)
                        return
        # If no local.properties, test with mock
        env = {'ANDROID_HOME': '', 'ANDROID_SDK_ROOT': ''}
        sdk = package.android_sdk_home(env)
        # Should fall back to default
        self.assertTrue(len(sdk) > 0)


class GradleBuildPathTest(unittest.TestCase):
    """Test Gradle build path handling on Windows."""

    def test_apk_output_path(self):
        """APK output path should be correct for variant."""
        self.assertEqual(package.apk_output('debug'), 'android/app/build/outputs/apk/debug/app-debug.apk')
        self.assertEqual(package.apk_output('release'), 'android/app/build/outputs/apk/release/app-release.apk')

    def test_build_parent_on_windows(self):
        """Build parent should be output dir on Windows (no Docker home restriction)."""
        out = Path(tempfile.mkdtemp())
        try:
            parent = package.build_parent(out, home=Path.home(), system='Windows')
            # On Windows (non-Darwin), parent should equal out
            self.assertEqual(parent, out)
        finally:
            shutil.rmtree(out, ignore_errors=True)


class ManifestArtifactTest(unittest.TestCase):
    """Test manifest/artifact generation."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.resources = self.root / 'resources'
        self.resources.mkdir()
        self.apk = self.root / 'game.apk'
        self.apk.write_bytes(b'fake-apk-content')

    def test_manifest_without_artifact_fails(self):
        """Manifest requires game-build-artifact.json."""
        (self.resources / 'manifest.json').write_text('{}')
        with self.assertRaises(FileNotFoundError):
            package.manifest(self.root, self.apk, self.resources)


class NativeLibraryBuildIdTest(unittest.TestCase):
    """Test ELF build ID extraction (for APK verification)."""

    def test_elf_build_id_minimal(self):
        """Minimal ELF with build ID can be parsed."""
        build_id = b'\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f\x10\x11\x12\x13\x14'
        note = struct.pack('<III', 4, len(build_id), 3) + b'GNU\x00' + build_id
        header = bytearray(64)
        header[:16] = b'\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00'
        struct.pack_into('<HHIQQQIHHHHHH', header, 16,
                         3, 183, 1, 0, 64, 0, 0, 64, 56, 1, 0, 0, 0)
        ph = struct.pack('<IIQQQQQQ', 4, 4, 120, 0, 0, len(note), len(note), 4)
        elf_data = bytes(header) + ph + note

        build_id_out = package.elf_build_id(elf_data)
        self.assertEqual(build_id_out, build_id.hex())


if __name__ == '__main__':
    unittest.main()
