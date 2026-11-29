# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Run the production Vulkan view planner's C suite on Windows ARM64.

Uses only official Vulkan headers from the installed NDK; Android libc headers
are not placed on MSVC's include path. No Vulkan API or driver is mocked.
The suite exercises pure production view decisions, not GPU execution.
"""
from pathlib import Path
import argparse
import os
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--view-header', type=Path)
    parser.add_argument('--creation-plan', action='store_true')
    parser.add_argument('--creation-snippet', type=Path)
    args = parser.parse_args()
    ndk = Path(os.environ.get('ANDROID_HOME', 'C:/Android/sdk')) / 'ndk'
    candidates = [v/'toolchains/llvm/prebuilt/windows-x86_64/sysroot/usr/include'
                  for v in ndk.iterdir() if v.is_dir() and
                  (v/'toolchains/llvm/prebuilt/windows-x86_64/sysroot/usr/include/vulkan/vulkan.h').is_file()]
    if not candidates:
        raise SystemExit('Installed NDK Vulkan headers not found')
    include = sorted(candidates)[-1]
    vcvars = Path('C:/Program Files/Microsoft Visual Studio/18/Community/VC/Auxiliary/Build/vcvarsall.bat')
    scratch = Path(os.environ.get('TMPDIR', str(Path.home()/'AppData/Local/hermes/cache/scratch')))
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='texview-', dir=scratch) as work:
        work = Path(work)
        shutil.copytree(include/'vulkan', work/'vulkan')
        if (include/'vk_video').is_dir():
            shutil.copytree(include/'vk_video', work/'vk_video')
        if args.view_header:
            shutil.copyfile(args.view_header, work/'nvn_vk_texview.h')
        source = ROOT/'android/tests/nvn_vk_texview_plan_test.c'
        if args.creation_plan:
            from texture_target_fixture import fixture
            source = work/'target_plan.c'
            snippet = args.creation_snippet.read_text('utf8') if args.creation_snippet else None
            source.write_text(fixture(snippet), 'utf8')
        exe = work/'view_plan.exe'
        dirs = [work, ROOT/'graphics/nvn/gfx/nvn', ROOT/'graphics/nvn/gfx/nvn/include', ROOT/'android/native/nvn']
        flags = ' '.join('/I"'+str(p)+'"' for p in dirs)
        batch = work/'build.cmd'
        # Clang understands the production headers' GNU atomics/weak attributes;
        # MSVC's ARM64 linker and Windows SDK still provide the native host ABI.
        clang = include.parents[2]/'bin/clang.exe'
        batch.write_text('@call "'+str(vcvars)+'" arm64 >nul\r\n@if errorlevel 1 exit /b 3\r\n@"'+str(clang)+'" --driver-mode=cl --target=aarch64-pc-windows-msvc /nologo /std:c11 /O2 /utf-8 /c '+flags+' "'+str(source)+'" /Fo:"'+str(work/'view_plan.obj')+'"\r\n@if errorlevel 1 exit /b %errorlevel%\r\n@cl /nologo "'+str(work/'view_plan.obj')+'" /Fe:"'+str(exe)+'"\r\n','utf8')
        built = subprocess.run(['cmd.exe','/d','/c',str(batch)],cwd=work,capture_output=True,text=True)
        if built.returncode:
            print(built.stdout+built.stderr)
            raise SystemExit(built.returncode)
        result = subprocess.run([str(exe)],capture_output=True,text=True)
        print(result.stdout+result.stderr,end='')
        raise SystemExit(result.returncode)


if __name__ == '__main__':
    main()
