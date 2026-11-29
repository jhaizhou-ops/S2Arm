# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Execute the production clear-park default (graphics/nvn/replay/rp_pass.c park_default / park_on) on Windows ARM64/MSVC.

11-25 SM-A9080 (Adreno 640, Qualcomm proprietary Vulkan): folding a full-screen clear into the next pass with draws (load = CLEAR)
left the RGB of the transparency pass's second colour target at 1.0 -> the scene composite added it -> white light radius.
Switching debug.s2a.nvk_clear_park to 0 at runtime fixed the picture at once; back to 1 brought it back. The default is now off on
Qualcomm Vulkan only. Each case runs in its own process (the default is cached). --negative-control changes the vendor id in memory:
cases 0 and 3 must then fail.
"""
from pathlib import Path
import argparse, json, os, re, subprocess, tempfile

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'graphics/nvn/replay/rp_pass.c'


def body(source, name):
    m = re.search(r'\bstatic\s+int\s+' + name + r'\s*\(void\)\s*\{', source)
    if not m:
        raise ValueError('Production function not found: ' + name)
    depth, end = 1, m.end()
    while depth:
        depth += (source[end] == '{') - (source[end] == '}'); end += 1
    return source[m.start():end]


PRELUDE = r'''
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef enum { NVN_GPU_API_METAL3 = 3, NVN_GPU_API_METAL4 = 4, NVN_GPU_API_VULKAN = 10 } nvn_gpu_api;
typedef struct { nvn_gpu_api api; uint32_t vendor_id; } nvn_gpu_caps;
enum { NVN_PLAT_LOG_INFO = 0 };
static nvn_gpu_caps g_caps; static int g_flag = -1, g_logs;
static void nvn_gpu_caps_get(nvn_gpu_caps *o) { *o = g_caps; }
static int nvn_plat_flag(const char *n, int d) { (void)n; return g_flag >= 0 ? g_flag : d; }
static void nvn_plat_log(int l, const char *c, const char *t) { (void)l; (void)c; (void)t; g_logs++; }
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL case %d line %d: %s\n", test, __LINE__, #x); return 1; } } while (0)
'''

MAIN = r'''
int main(int argc, char **argv) {
    int test = argc > 1 ? atoi(argv[1]) : -1;
    switch (test) {
    case 0: g_caps.api = NVN_GPU_API_VULKAN; g_caps.vendor_id = 0x5143; CHECK(park_on() == 0); CHECK(park_on() == 0); CHECK(g_logs == 1); break;
    case 1: g_caps.api = NVN_GPU_API_VULKAN; g_caps.vendor_id = 0x13B5; CHECK(park_on() == 1); CHECK(g_logs == 0); break;   /* Arm Mali */
    case 2: g_caps.api = NVN_GPU_API_METAL4; g_caps.vendor_id = 0x5143; CHECK(park_on() == 1); break;                      /* not Vulkan */
    case 3: g_caps.api = 0; CHECK(park_on() == 1);                                                                          /* backend not open yet: on, not cached */
            g_caps.api = NVN_GPU_API_VULKAN; g_caps.vendor_id = 0x5143; CHECK(park_on() == 0); break;
    case 4: g_caps.api = NVN_GPU_API_VULKAN; g_caps.vendor_id = 0x5143; g_flag = 1; CHECK(park_on() == 1); break;           /* explicit switch wins */
    case 5: g_caps.api = NVN_GPU_API_VULKAN; g_caps.vendor_id = 0x13B5; g_flag = 0; CHECK(park_on() == 0); break;
    default: return 2;
    }
    return 0;
}
'''


def main():
    ap = argparse.ArgumentParser(); ap.add_argument('--negative-control', action='store_true'); args = ap.parse_args()
    if os.name != 'nt':
        raise SystemExit('This acceptance runner requires Windows ARM64/MSVC.')
    src = SOURCE.read_text('utf8')
    funcs = body(src, 'park_default') + '\n' + body(src, 'park_on')
    if args.negative_control:
        if '0x5143u' not in funcs: raise SystemExit('negative-control anchor missing')
        funcs = funcs.replace('0x5143u', '0x5144u')
    vcvars = Path('C:/Program Files/Microsoft Visual Studio/18/Community/VC/Auxiliary/Build/vcvarsall.bat')
    scratch = Path(os.environ.get('TMPDIR', str(Path.home() / 'AppData/Local/hermes/cache/scratch'))); scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='clear-park-', dir=scratch) as work:
        work = Path(work); c = work / 't.c'; exe = work / 't.exe'
        c.write_text(PRELUDE + funcs + MAIN, 'utf8')
        (work / 'b.cmd').write_text('@call "' + str(vcvars) + '" arm64 >nul\r\n@if errorlevel 1 exit /b 3\r\n@cl /nologo /O2 /std:c11 /utf-8 "' + str(c) + '" /Fe:"' + str(exe) + '" /Fo:"' + str(work / 't.obj') + '"\r\n', 'utf8')
        b = subprocess.run(['cmd.exe', '/d', '/c', str(work / 'b.cmd')], cwd=work, capture_output=True, text=True)
        if b.returncode:
            print(b.stdout + b.stderr); raise SystemExit(b.returncode)
        failures = []
        for i in range(6):
            r = subprocess.run([str(exe), str(i)], capture_output=True, text=True)
            if r.returncode: failures.append(i); print(r.stderr.strip())
    print(json.dumps({'cases': 6, 'failures': failures, 'negative_control': args.negative_control, 'production_functions_executed': 2}))
    raise SystemExit(bool(failures))


if __name__ == '__main__':
    main()
