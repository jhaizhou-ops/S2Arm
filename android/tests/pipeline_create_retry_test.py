# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Execute the production pipeline-create retry helpers against a deterministic driver stub.

Windows ARM64 host test (same toolchain contract as replay_wait_backpressure_test.py).
The two helpers are extracted verbatim from android/native/nvn/backend_vulkan.c; only the
Vulkan entry points and the handful of Vulkan types they touch are stubbed. The stub driver
models the Adreno proprietary compiler that fails a pipeline with "No UGPR spill support"
unless VK_PIPELINE_CREATE_DISABLE_OPTIMIZATION_BIT is set (mode 1), or that always fails (mode 2).

--negative-control strips the retry flag from the production source in memory: the
"driver only links without optimisation" cases must then fail, proving the test can see
the difference between "retried with a different allocation" and "called twice unchanged".
"""
from pathlib import Path
import argparse
import json
import os
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'android/native/nvn/backend_vulkan.c'
FUNCS = ('pipe_create_compute_retry', 'pipe_create_graphics_retry')


def body(source, name):
    clean = re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"', lambda m: ' ' * len(m[0]), source, flags=re.S)
    match = re.search(r'\bstatic\s+VkResult\s+' + name + r'\s*\([^;{}]*\)\s*\{', clean)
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
typedef int32_t VkResult;
typedef uint32_t VkFlags;
typedef VkFlags VkPipelineCreateFlags;
typedef struct dev_s *VkDevice;
typedef struct plc_s *VkPipelineCache;
typedef struct pipe_s *VkPipeline;
#define VK_NULL_HANDLE NULL
#define VK_SUCCESS 0
#define VK_ERROR_DEVICE_LOST (-4)
#define VK_ERROR_UNKNOWN (-13)
#define VK_PIPELINE_CREATE_DISABLE_OPTIMIZATION_BIT 0x00000001u
#define VK_PIPELINE_CREATE_ALLOW_DERIVATIVES_BIT 0x00000002u
typedef struct { int sType; const void *pNext; VkPipelineCreateFlags flags; } VkComputePipelineCreateInfo;
typedef struct { int sType; const void *pNext; VkPipelineCreateFlags flags; } VkGraphicsPipelineCreateInfo;
static int mode, calls; static VkResult fail_code = VK_ERROR_UNKNOWN; static VkPipelineCreateFlags seen[4];
static struct pipe_s { int x; } real_pipe;
static VkResult driver(VkPipelineCreateFlags flags, VkPipeline *out) {
    if (calls < 4) seen[calls] = flags;
    calls++;
    if (mode == 0 || (mode == 1 && (flags & VK_PIPELINE_CREATE_DISABLE_OPTIMIZATION_BIT))) { *out = &real_pipe; return VK_SUCCESS; }
    *out = (VkPipeline)(uintptr_t)0xdead;   /* garbage the helper must not hand back as a pipeline */
    return fail_code;
}
static VkResult vkCreateComputePipelines(VkDevice d, VkPipelineCache c, uint32_t n, const VkComputePipelineCreateInfo *ci, const void *a, VkPipeline *out) {
    (void)d; (void)c; (void)n; (void)a; return driver(ci->flags, out);
}
static VkResult vkCreateGraphicsPipelines(VkDevice d, VkPipelineCache c, uint32_t n, const VkGraphicsPipelineCreateInfo *ci, const void *a, VkPipeline *out) {
    (void)d; (void)c; (void)n; (void)a; return driver(ci->flags, out);
}
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr,"FAIL case %d line %d: %s\n",test,__LINE__,#expr); return 1; } } while (0)
'''

MAIN = r'''
#define RUN(fn, Info) do { \
    Info ci = {0, NULL, start}; VkPipeline p = VK_NULL_HANDLE; VkResult first = 12345; \
    r = fn(NULL, NULL, &ci, &p, &first); \
    out_first = first; out_pipe = p; out_flags = ci.flags; } while (0)
int main(int argc, char **argv) {
    int test = argc > 1 ? atoi(argv[1]) : -1;
    int gfx = test >= 5; int k = test % 5;
    VkPipelineCreateFlags start = VK_PIPELINE_CREATE_ALLOW_DERIVATIVES_BIT;
    VkResult r, out_first; VkPipeline out_pipe; VkPipelineCreateFlags out_flags;
    if (k == 0) mode = 0;
    if (k == 1) mode = 1;
    if (k == 2) mode = 2;
    if (k == 3) { mode = 2; fail_code = VK_ERROR_DEVICE_LOST; }
    if (k == 4) { mode = 2; start |= VK_PIPELINE_CREATE_DISABLE_OPTIMIZATION_BIT; }
    if (test < 0 || test > 9) return 2;
    if (gfx) RUN(pipe_create_graphics_retry, VkGraphicsPipelineCreateInfo); else RUN(pipe_create_compute_retry, VkComputePipelineCreateInfo);
    CHECK(out_flags == start);                                   /* caller's create info is restored */
    switch (k) {
    case 0: /* healthy driver: exactly one create, untouched flags */
        CHECK(r == VK_SUCCESS && out_first == VK_SUCCESS && calls == 1 && out_pipe == &real_pipe); break;
    case 1: /* driver links only without optimisation (Adreno UGPR spill): second create succeeds with the bit added */
        CHECK(out_first == VK_ERROR_UNKNOWN); CHECK(calls == 2);
        CHECK(!(seen[0] & VK_PIPELINE_CREATE_DISABLE_OPTIMIZATION_BIT));
        CHECK(seen[1] == (start | VK_PIPELINE_CREATE_DISABLE_OPTIMIZATION_BIT));
        CHECK(r == VK_SUCCESS && out_pipe == &real_pipe); break;
    case 2: /* still failing: real failure reported, never a fake success */
        CHECK(calls == 2 && r == VK_ERROR_UNKNOWN && out_first == VK_ERROR_UNKNOWN); CHECK(r != VK_SUCCESS); break;
    case 3: /* device lost is not a compiler problem: no retry */
        CHECK(calls == 1 && r == VK_ERROR_DEVICE_LOST); break;
    case 4: /* caller already disabled optimisation: nothing different to try */
        CHECK(calls == 1 && r == VK_ERROR_UNKNOWN); break;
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
        # Old behaviour equivalent: the second create is issued with the caller's flags unchanged.
        source = source.replace('ci->flags |= VK_PIPELINE_CREATE_DISABLE_OPTIMIZATION_BIT;', ';')
    vcvars = Path('C:/Program Files/Microsoft Visual Studio/18/Community/VC/Auxiliary/Build/vcvarsall.bat')
    scratch = Path(os.environ.get('TMPDIR', str(Path.home() / 'AppData/Local/hermes/cache/scratch')))
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='pipe-retry-', dir=scratch) as work:
        work = Path(work)
        c = work / 'pipe_retry.c'
        exe = work / 'pipe_retry.exe'
        c.write_text(PRELUDE + '\n' + '\n'.join(body(source, f) for f in FUNCS) + '\n' + MAIN, 'utf8')
        batch = work / 'build.cmd'
        batch.write_text('@call "' + str(vcvars) + '" arm64 >nul\r\n@if errorlevel 1 exit /b 3\r\n@cl /nologo /O2 /std:c11 /utf-8 "' + str(c) + '" /Fe:"' + str(exe) + '" /Fo:"' + str(work / 'pipe_retry.obj') + '"\r\n', 'utf8')
        built = subprocess.run(['cmd.exe', '/d', '/c', str(batch)], cwd=work, capture_output=True, text=True)
        if built.returncode:
            print(built.stdout + built.stderr)
            raise SystemExit(built.returncode)
        failures = []
        for index in range(10):
            result = subprocess.run([str(exe), str(index)], capture_output=True, text=True)
            if result.returncode:
                failures.append(index)
                print(result.stderr.strip())
        print(json.dumps({'cases': 10, 'failures': failures, 'negative_control': args.negative_control,
                          'production_functions_executed': len(FUNCS)}))
        raise SystemExit(bool(failures))


if __name__ == '__main__':
    main()
