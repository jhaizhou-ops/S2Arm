# SPDX-License-Identifier: Apache-2.0
import hashlib
import json
import os
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch
from pack.targets.android import package
from tests.rewriter_data_patch_test import write_fixture
from tests.android_category_handoff_test import make_pack


class CategoryGuardTest(unittest.TestCase):
    def setUp(self):
        self.temporary=tempfile.TemporaryDirectory()
        self.work=Path(self.temporary.name)
        self.root=self.work/'root'
        (self.root/'exefs').mkdir(parents=True)
        (self.root/'s2a_caps.tsv').write_text('plat\tandroid\nwiden\t0\n',encoding='utf-8')
        self.source=self.root/'exefs/main';write_fixture(self.source)
        raw=self.source.read_bytes()
        npdm=bytearray(0xa0);struct.pack_into('<I',npdm,0x70,0x80);npdm[0x80:0x84]=b'ACI0';struct.pack_into('<Q',npdm,0x90,17)
        (self.root/'exefs/main.npdm').write_bytes(npdm)
        self.profile={'schema':'s2a-category-profile-v1','category':'D2','titleId':format(17,'016X'),'modules':{'main':{'buildId':raw[0x40:0x60].hex(),'sourceSha256':hashlib.sha256(raw).hexdigest(),'patches':[{'offset':0x1301,'original':bytes(16).hex(),'replacement':b'offline-default\0'.hex()}]}}}

    def tearDown(self):
        self.temporary.cleanup()

    def prepare(self):
        path=self.work/'profile.json';path.write_text(json.dumps(self.profile),encoding='utf-8')
        return package.prepare_category('D2',self.root,self.work/'policy',path)

    def test_standard_does_not_read_or_create_policy(self):
        self.assertIsNone(package.prepare_category('standard',self.work/'missing',self.work/'policy'))
        self.assertFalse((self.work/'policy').exists())

    def test_same_build_modified_source_is_rejected(self):
        raw=bytearray(self.source.read_bytes());raw[-1]^=1;self.source.write_bytes(raw)
        with self.assertRaises(ValueError):self.prepare()
        self.assertFalse((self.work/'policy').exists())

    def test_wrong_title_is_rejected(self):
        self.profile['titleId']=format(18,'016X')
        with self.assertRaises(ValueError):self.prepare()
        self.assertFalse((self.work/'policy').exists())

    def test_malformed_build_identifier_is_not_repaired(self):
        self.profile['modules']['main']['buildId']='0'*63
        with self.assertRaises(ValueError):self.prepare()

    def test_out_of_segment_patch_is_rejected(self):
        self.profile['modules']['main']['patches'][0]['offset']=0x9000
        with self.assertRaises(ValueError):self.prepare()

    def test_overlapping_patch_is_rejected(self):
        rows=self.profile['modules']['main']['patches'];rows.append(dict(rows[0]))
        with self.assertRaises(ValueError):self.prepare()

    def test_real_rewrite_consumes_prepared_policy_and_receipts(self):
        binary=os.environ.get('S2A_TEST_REWRITER_CLI')
        self.assertTrue(binary and Path(binary).is_file(),'real native CLI required')
        prepared=self.prepare();raw=self.source.read_bytes()
        env=dict(prepared['environment'],S2A_REWRITER_C=binary,S2A_CPATCH='none',S2A_COMMUNITY_PATCHES='0')
        with patch.dict(os.environ,env):
            make_pack.rewrite(str(self.root/'exefs'),str(self.work/'rewritten'))
        image=(self.work/'rewritten/main.patched.bin').read_bytes()
        self.assertEqual(image[0x1301:0x1311],b'offline-default\0')
        self.assertEqual(self.source.read_bytes(),raw)


if __name__=='__main__':unittest.main()
