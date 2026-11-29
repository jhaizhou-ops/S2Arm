# SPDX-License-Identifier: Apache-2.0
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from pack.targets.android import package

ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('category_make_pack',ROOT/'android/tools/make_pack.py')
make_pack=importlib.util.module_from_spec(spec);spec.loader.exec_module(make_pack)


class CategoryHandoffTest(unittest.TestCase):
    def test_package_cli_forwards_D2(self):
        with patch.object(sys,'argv',['package','--root','neutral-input','--out','neutral-output','--category','D2']),patch.object(package,'package',return_value={}) as build,patch('sys.stdout',new_callable=io.StringIO):
            self.assertEqual(package.main(),0)
        self.assertEqual(build.call_args.kwargs['category'],'D2')

    def test_required_patch_report_is_not_silently_skipped(self):
        verify=getattr(make_pack,'verify_category_patches',None)
        self.assertTrue(callable(verify),'required patch receipt gate is missing')
        with tempfile.TemporaryDirectory() as temporary,patch.dict(make_pack.os.environ,{'S2A_CATEGORY_PATCH_COUNTS':json.dumps({'main':1})}):
            stage=Path(temporary)
            with self.assertRaises(ValueError):verify(stage,'main')
            (stage/'main.code_patch.tsv').write_text('偏移\t结果\t方式\t说明\n100\t跳过\t偏移\tbad\n',encoding='utf-8')
            with self.assertRaises(ValueError):verify(stage,'main')
            (stage/'main.code_patch.tsv').write_text('偏移\t结果\t方式\t说明\n100\t已打\t偏移\t\n',encoding='utf-8')
            verify(stage,'main')


if __name__=='__main__':unittest.main()
