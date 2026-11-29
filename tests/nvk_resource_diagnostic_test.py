import re
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
class ResourceDiagnosticWiringTest(unittest.TestCase):
    def test_resource_subtimers_are_declared_recorded_and_reported(self):
        base=ROOT/'graphics/nvn/replay'
        header=(base/'rp_exec.h').read_text('utf8')
        resource=(base/'rp_res.c').read_text('utf8')
        present=(base/'rp_present.c').read_text('utf8')
        for metric in ('RP_PERF_RES_ALIAS_NS','RP_PERF_RES_CPU_NS','RP_PERF_TEX_TRACK_NS','RP_PERF_TEX_DESWIZZLE_NS','RP_PERF_TEX_UPLOAD_NS'):
            with self.subTest(metric=metric):
                self.assertEqual(len(re.findall(r'\b'+metric+r'\b',header)),1)
                self.assertRegex(resource,r'rp_perf_add\('+metric+r',')
                self.assertIn('pf['+metric+'] / 1e6 / fs',present)
if __name__=='__main__':unittest.main()
