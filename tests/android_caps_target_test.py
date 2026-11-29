import sys,tempfile,unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from pack.orch import stages as st,oneclick_win as one

class Deps:
    def __init__(self,target):self.env={'S2A_PACK_PLAT':target,'S2A_TARGET':target};self.calls=[]
    def record(self,*a):pass
    def python(self,*args,**kwargs):
        self.calls.append(args)
        if args[1]=='signal-files':return ('runtime/shared.c','')
        if args[1]=='signal-hash':return ('same-source-hash','')
        return ('1\tfixture\t0\tfixture\t1\n1\tfixture\t0\tfixture\t1\n',0)

class AndroidCapsTargetTest(unittest.TestCase):
    def test_android_caps_uses_android_policy_and_header(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);deps=Deps('android');st.Stages._caps(root,deps)
            for filename in ('s2a_caps.tsv','s2a_caps.all.tsv'):
                self.assertEqual((root/filename).read_text('utf8').splitlines()[0],'plat\tandroid')
            self.assertEqual(deps.calls[0][-1],'android')
    def test_caps_key_distinguishes_targets_even_if_signals_match(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);(root/'.stage_rewrite').write_text('original fixture')
            a,_=st.Stages._caps_plan(root,Deps('android'));b,_=st.Stages._caps_plan(root,Deps('apple'))
            self.assertNotEqual(a,b)
    def test_windows_stage_runner_passes_target_to_both_children(self):
        with tempfile.TemporaryDirectory() as d:
            class Run:
                out=Path(d)
                calls=[]
                def step(self,label,fn):return fn()
                def sh(self,args,log,env=None):self.calls.append(dict(env))
            run=Run()
            with patch.object(one,'nx_unpack',return_value=Path(d)/'fixture.exe'),patch.object(one,'prebuilt',return_value=Path(d)/'fixture.exe'):
                one.stages(run,'original-fixture',Path(d),Path(d),target='android')
            self.assertEqual(len(run.calls),2)
            for env in run.calls:
                self.assertEqual(env['S2A_TARGET'],'android');self.assertEqual(env['S2A_PACK_PLAT'],'android')
if __name__=='__main__':unittest.main()
