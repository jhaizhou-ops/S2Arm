# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Execute production wait/Finish bodies with a deterministic fence backend.

Windows ARM64 host test. Only external fence/flag/metrics boundaries are stubbed;
no replay wait logic is copied or mocked. Each case uses a fresh native process
because the production wait function intentionally caches its selected policy.
"""
from pathlib import Path
import argparse
import json
import os
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'graphics/nvn/replay/rp_exec.c'


def body(source, name):
    clean = re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"', lambda m: ' ' * len(m[0]), source, flags=re.S)
    match = re.search(r'\b(?:int|uint64_t)\s+' + name + r'\s*\([^;{}]*\)\s*\{', clean)
    if not match:
        raise ValueError('Production function not found: ' + name)
    depth = 1
    end = match.end()
    while depth:
        depth += (clean[end] == '{') - (clean[end] == '}')
        end += 1
    return source[match.start():end]


PRELUDE = r'''
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define SUB_STEP 64ull
#define __ATOMIC_ACQUIRE 0
#define __ATOMIC_RELEASE 0
#define __ATOMIC_ACQ_REL 0
#define __atomic_load_n(p,o) (*(p))
#define __atomic_store_n(p,v,o) ((void)(*(p)=(v)))
#define __atomic_sub_fetch(p,v,o) (*(p)-=(v))
#define RP_PERF_FIN_SKIP 0
#define RP_PERF_WAIT_NS 1
#define RP_PERF_WAIT_N 2
#define RP_PERF_WAIT_ALREADY_N 3
#define RP_PERF_WAIT_FAKED_N 4
#define NVN_GPU_E_FAILED 2
#define NVN_GPU_E_DEVICE 3
static uint64_t g_fence=64, g_finish_prev, g_effect_fence, g_done_fence;
static uint64_t g_wait_effect_fence;
static int g_lag_budget, g_wrote_since_wait;
static int configured=-1, flips, backend_calls, backend_code;
static uint64_t waited_fence, waited_timeout;
typedef struct { int code; } nvn_gpu_rc;
static int nvn_plat_flag(const char *name, int fallback) { (void)name; return configured < 0 ? fallback : configured; }
static void rp_buf_frame_flip(void) { flips++; }
static uint64_t now_ns(void) { return 0; }
static void pf_add(int key, uint64_t value) { (void)key; (void)value; }
static int rp_fence_done(uint64_t fence) { return fence <= g_done_fence; }
static int nvn_gpu_ok(nvn_gpu_rc result) { return result.code == 0; }
static nvn_gpu_rc nvn_gpu_fence_wait(uint64_t fence, uint64_t timeout, void *error) {
    nvn_gpu_rc result = {backend_code}; (void)error;
    backend_calls++; waited_fence=fence; waited_timeout=timeout; return result;
}
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr,"FAIL line %d: %s\n",__LINE__,#expr); return 1; } } while (0)
'''
MAIN = r'''
int main(int argc, char **argv) {
    int test = argc > 1 ? atoi(argv[1]) : -1;
    switch(test) {
    case 0: /* Default Finish preserves the real completion fence and one mirror. */
        CHECK(nvn_be_finish_publish() == 64); CHECK(flips == 0); break;
    case 1: /* Explicit opt-in remains available for measured overlap. */
        configured=1; CHECK(nvn_be_finish_publish() == 0); CHECK(flips == 1); break;
    case 2: /* Default SyncWait reaches the real backend with the original timeout. */
        CHECK(nvn_be_wait(64,123) == 1); CHECK(backend_calls == 1);
        CHECK(waited_fence == 64 && waited_timeout == 123); CHECK(flips == 0); break;
    case 3: /* Already completed work never creates a redundant backend wait. */
        g_done_fence=64; CHECK(nvn_be_wait(64,123) == 1); CHECK(backend_calls == 0); CHECK(flips == 0); break;
    case 4: /* A real timeout must not be reported as a satisfied wait. */
        backend_code=1; CHECK(nvn_be_wait(64,123) == 0); CHECK(backend_calls == 1); break;
    case 5: /* Explicit overlap cannot bypass outstanding guest-visible writes. */
        configured=1; g_wait_effect_fence=64; CHECK(nvn_be_wait(64,123) == 1);
        CHECK(backend_calls == 1); CHECK(flips == 0); break;
    case 6: /* Explicit read-only overlap is unchanged, not silently removed. */
        configured=1; CHECK(nvn_be_wait(64,123) == 1); CHECK(backend_calls == 0); CHECK(flips == 1); break;
    case 7: /* Existing failed-timeline termination semantics stay unchanged. */
        backend_code=NVN_GPU_E_FAILED; CHECK(nvn_be_wait(64,123) == 1); CHECK(backend_calls == 1); break;
    default: return 2;
    }
    return 0;
}
'''


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--negative-control', action='store_true')
    args = parser.parse_args()
    if os.name != 'nt':
        raise SystemExit('This acceptance runner requires Windows ARM64/MSVC.')
    source = SOURCE.read_text('utf8')
    if args.negative_control:
        source = source.replace('nvn_plat_flag("nvk_finish_lag", 0)', 'nvn_plat_flag("nvk_finish_lag", 1)')
        source = source.replace('nvn_plat_flag("nvk_sync_lag", 0)', 'nvn_plat_flag("nvk_sync_lag", 1)')
    vcvars = Path('C:/Program Files/Microsoft Visual Studio/18/Community/VC/Auxiliary/Build/vcvarsall.bat')
    scratch = Path(os.environ.get('TMPDIR', str(Path.home()/'AppData/Local/hermes/cache/scratch')))
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='replay-wait-', dir=scratch) as work:
        work = Path(work)
        c = work/'wait_policy.c'
        exe = work/'wait_policy.exe'
        c.write_text(PRELUDE + '\n' + body(source, 'nvn_be_finish_publish') + '\n' + body(source, 'nvn_be_wait') + '\n' + MAIN, 'utf8')
        batch = work/'build.cmd'
        batch.write_text('@call "'+str(vcvars)+'" arm64 >nul\r\n@if errorlevel 1 exit /b 3\r\n@cl /nologo /O2 /std:c11 /utf-8 "'+str(c)+'" /Fe:"'+str(exe)+'" /Fo:"'+str(work/'wait_policy.obj')+'"\r\n', 'utf8')
        built = subprocess.run(['cmd.exe','/d','/c',str(batch)], cwd=work, capture_output=True, text=True)
        if built.returncode:
            print(built.stdout + built.stderr)
            raise SystemExit(built.returncode)
        failures=[]
        for index in range(8):
            result=subprocess.run([str(exe),str(index)],capture_output=True,text=True)
            if result.returncode:
                failures.append(index)
                print(result.stderr.strip())
        print(json.dumps({'cases':8,'failures':failures,'negative_control':args.negative_control,'production_functions_executed':2}))
        raise SystemExit(bool(failures))


if __name__ == '__main__':
    main()
