import sys,tempfile,unittest,json,os,time
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from pack.targets.android.package import verify_native_optimized

class WindowsCompileAuditTest(unittest.TestCase):
    def fixture(self,root,optimization):
        p=root/'android/app/.cxx/Debug/original-fixture/arm64-v8a/compile_commands.json';p.parent.mkdir(parents=True)
        p.write_text(json.dumps([{'file':r'E:\fixture\android\app\src\main\cpp\runtime.c','command':'clang.exe '+optimization+' -DNDEBUG -o CMakeFiles/s2arm_android.dir/runtime.c.o'}]),'utf8');return p
    def test_windows_optimized_source_is_recognized(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);self.fixture(root,'-O2');verify_native_optimized(root,'debug')
    def test_windows_unoptimized_source_is_rejected_for_optimization(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);self.fixture(root,'-O0')
            with self.assertRaisesRegex(ValueError,'未按优化编译'):verify_native_optimized(root,'debug')
    def test_old_commands_are_not_accepted(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);p=self.fixture(root,'-O2');os.utime(p,ns=(1,1))
            with self.assertRaisesRegex(ValueError,'找不到本次'):verify_native_optimized(root,'debug',time.time_ns())
if __name__=='__main__':unittest.main()
