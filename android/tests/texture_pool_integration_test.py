"""Execute real production texture pool and allocation block with fake driver boundaries."""
from pathlib import Path
import argparse,subprocess,tempfile,shutil,json
ROOT=Path(__file__).resolve().parents[2]
def main():
 parser=argparse.ArgumentParser();parser.add_argument('--negative-control',action='store_true');args=parser.parse_args()
 source=(ROOT/'android/native/nvn/backend_vulkan.c').read_text('utf8')
 start=source.index('nvn_gpu_rc nvn_gpu_tex_create(');a=source.index('    VkMemoryRequirements req;',start);b=source.index('    LIFE_ADD(1);',a);fragment=source[a:b]
 a=source.index('static struct s2a_vk_tex_pool g_texmem_pool;');b=source.index('// 调用方持 g_mu。贴图',a);wrappers=source[a:b]
 if args.negative_control:
  original='return nvn_plat_flag("nvk_texmem", 1) != 0;';assert original in wrappers;wrappers=wrappers.replace(original,'return 0;')
 fixture=(ROOT/'android/tests/texture_pool_fixture.c').read_text('utf8').replace('/* PRODUCTION_WRAPPERS */',wrappers).replace('/* PRODUCTION_ALLOCATION */',fragment)
 ndk=Path('C:/Android/sdk/ndk');incs=sorted(p/'toolchains/llvm/prebuilt/windows-x86_64/sysroot/usr/include' for p in ndk.iterdir() if (p/'toolchains/llvm/prebuilt/windows-x86_64/sysroot/usr/include/vulkan/vulkan.h').is_file());assert incs;include=incs[-1]
 scratch=Path.home()/'AppData/Local/hermes/cache/scratch';scratch.mkdir(parents=True,exist_ok=True)
 with tempfile.TemporaryDirectory(prefix='texture-budget-',dir=scratch) as tmp:
  work=Path(tmp);shutil.copytree(include/'vulkan',work/'vulkan');shutil.copytree(include/'vk_video',work/'vk_video');c=work/'allocation.c';c.write_text(fixture,'utf8');exe=work/'allocation.exe'
  vcvars=Path('C:/Program Files/Microsoft Visual Studio/18/Community/VC/Auxiliary/Build/vcvarsall.bat');batch=work/'build.cmd';flags=' /I"'+str(work)+'" /I"'+str(ROOT/'android/native/nvn')+'"'
  batch.write_text('@call "'+str(vcvars)+'" arm64 >nul\r\n@if errorlevel 1 exit /b 3\r\n@cl /nologo /std:c11 /O2 /utf-8'+flags+' "'+str(c)+'" /Fe:"'+str(exe)+'"\r\n','utf8')
  build=subprocess.run(['cmd.exe','/d','/c',str(batch)],cwd=work,capture_output=True,text=True,timeout=60)
  if build.returncode:print(json.dumps({'build_exit':build.returncode,'build_failed':True}));print(build.stdout+build.stderr);return build.returncode
  result=subprocess.run([str(exe)],capture_output=True,text=True,timeout=30);print(result.stdout+result.stderr,end='');return result.returncode
if __name__=='__main__':raise SystemExit(main())
