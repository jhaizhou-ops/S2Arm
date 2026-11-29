import sys,unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from pack.targets.android import package as pkg

class HostToolEnvironmentTest(unittest.TestCase):
    def test_windows_host_compiler_and_cache_are_preserved(self):
        base={'PATH':'original fixture'};source={'CC':'fixture-cc.cmd','CXX':'fixture-cxx.cmd','INCLUDE':'fixture-includes','LIB':'fixture-libs','S2A_REWRITER_CACHE':'fixture-cache','CMAKE_GENERATOR':'NMake Makefiles'}
        with patch.object(pkg.platform,'system',return_value='Windows'):
            actual=pkg.host_tool_environment(base,source)
        for key,value in source.items():self.assertEqual(actual[key],value)
        self.assertEqual(base,{'PATH':'original fixture'})
    def test_unrelated_values_and_binary_override_are_not_forwarded(self):
        with patch.object(pkg.platform,'system',return_value='Windows'):
            actual=pkg.host_tool_environment({'PATH':'fixture'}, {'UNRELATED':'fixture','S2A_REWRITER_C':'fixture-override','S2A_KEYS':'fixture-credential'})
        self.assertEqual(actual,{'PATH':'fixture'})
    def test_non_windows_keeps_filtered_environment(self):
        with patch.object(pkg.platform,'system',return_value='Darwin'):
            self.assertEqual(pkg.host_tool_environment({'PATH':'fixture'},{'CC':'fixture-cc'}),{'PATH':'fixture'})
if __name__=='__main__':unittest.main()
