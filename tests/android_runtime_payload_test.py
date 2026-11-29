# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
import sys
import struct
import tempfile
import unittest
import zipfile
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from pack.targets.android import windows_build as w


def elf(machine=183, alignment=16384):
    b = bytearray(120)
    b[:6] = b'\x7fELF\x02\x01'
    struct.pack_into('<H', b, 18, machine)
    struct.pack_into('<Q', b, 32, 64)
    struct.pack_into('<HH', b, 54, 56, 1)
    struct.pack_into('<IIQQQQQQ', b, 64, 1, 5, 0, 0, 0, 120, 120, alignment)
    return bytes(b)


class RuntimePayloadTest(unittest.TestCase):
    def test_incremental_project_build_keeps_native_cache(self):
        self.assertNotIn(':app:clean', w.gradle_arguments('project', 'debug', clean=False))
        self.assertIn(':app:clean', w.gradle_arguments('project', 'debug'))

    def test_existing_stager_cannot_publish_runtime_without_openssl(self):
        with tempfile.TemporaryDirectory() as d:
            repo = Path(d) / 'repo'
            static = repo / 'build/android-cs/static'
            static.mkdir(parents=True)
            (static / 'libs2a_cs.a').write_bytes(b'archive')
            paths = []
            for n in w.CODEC_ARCHIVES:
                p = static / n
                p.write_bytes(b'archive')
                paths.append(str(p))
            (static / 'link.txt').write_text('\n'.join(paths), encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'libssl'):
                w.prepare_runtime_inputs(repo, Path(d) / 'snapshot', {})

    def test_missing_openssl_is_rejected_before_gradle(self):
        with tempfile.TemporaryDirectory() as d:
            with self.assertRaisesRegex(ValueError, 'libssl'):
                w.verify_runtime_payload(Path(d))

    def test_arm64_16k_payload_is_accepted(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d)
            for n in ('libssl.so', 'libcrypto.so'):
                (p / 'jniLibs/arm64-v8a').mkdir(parents=True, exist_ok=True)
                (p / 'jniLibs/arm64-v8a' / n).write_bytes(elf())
            (p / 'assets/licenses').mkdir(parents=True)
            (p / 'assets/licenses/openssl-LICENSE.txt').write_text('Apache-2.0')
            self.assertEqual(len(w.verify_runtime_payload(p)), 3)

    def test_wrong_abi_and_page_size_are_rejected(self):
        for data in (elf(machine=62), elf(alignment=4096), b'not ELF'):
            with self.subTest(data=data[:20]):
                with self.assertRaises(ValueError):
                    w.verify_arm64_library(data, 'test.so')

    def test_apk_missing_runtime_library_is_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'test.apk'
            with zipfile.ZipFile(p, 'w') as z:
                z.writestr('lib/arm64-v8a/libssl.so', elf())
            with self.assertRaisesRegex(ValueError, 'libcrypto'):
                w.verify_apk_runtime(p)


if __name__ == '__main__':
    unittest.main()
