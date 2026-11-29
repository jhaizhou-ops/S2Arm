# SPDX-License-Identifier: Apache-2.0
"""Category policies are version-bound build inputs, not network-service fakes."""
import hashlib
import json
from pathlib import Path
import struct
import tempfile
import unittest
from pack.targets.android import package
from tests.rewriter_data_patch_test import write_fixture


class CategoryBackendTest(unittest.TestCase):
    def test_prepares_version_bound_offline_policy_without_mutating_input(self):
        prepare=getattr(package,'prepare_category',None)
        self.assertTrue(callable(prepare),'category backend is missing')
        with tempfile.TemporaryDirectory() as temporary:
            work=Path(temporary);root=work/'root';(root/'exefs').mkdir(parents=True)
            source=root/'exefs/main';write_fixture(source);raw=source.read_bytes()
            npdm=bytearray(0xa0);struct.pack_into('<I',npdm,0x70,0x80);npdm[0x80:0x84]=b'ACI0';struct.pack_into('<Q',npdm,0x90,17)
            (root/'exefs/main.npdm').write_bytes(npdm)
            profile={'schema':'s2a-category-profile-v1','category':'D2','titleId':format(17,'016X'),'modules':{'main':{'buildId':raw[0x40:0x60].hex(),'sourceSha256':hashlib.sha256(raw).hexdigest(),'patches':[{'offset':0x1301,'original':bytes(16).hex(),'replacement':b'offline-default\0'.hex()}]}}}
            profile_path=work/'profile.json';profile_path.write_text(json.dumps(profile),encoding='utf-8')
            result=prepare('D2',root,work/'policy',profile_path)
            self.assertEqual(result['metadata']['category'],'D2')
            self.assertEqual(result['metadata']['defaultMode'],'offline')
            self.assertEqual(result['metadata']['patchCounts'],{'main':1})
            self.assertIn('[data]',Path(result['environment']['S2A_CODE_PATCH']).read_text('utf-8'))
            self.assertEqual(source.read_bytes(),raw)


if __name__=='__main__':
    unittest.main()
