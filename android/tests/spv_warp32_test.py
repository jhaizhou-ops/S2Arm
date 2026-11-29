# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Execute the production warp-32 emulation pass (android/native/nvn/backend_vulkan.c, nvn_spv_warp32 block) on Windows ARM64/MSVC.

The block is extracted by its markers and run on the project's own fixture (android/tests/fixtures/ballot_gpu_test.spv: 4 ballots,
2 lane reads; no game data). Checks: 6 sites rewritten; no OpGroupNonUniformBallot left; 2 segment reductions per ballot; every ballot
becomes uvec4(segment word, 0, 0, 0); every lane read is masked with 31; spirv-val (Vulkan SDK) accepts the result when installed.
--negative-control drops the lane mask in memory: the lane check must then fail.
"""
from pathlib import Path
import argparse, json, os, struct, subprocess, tempfile

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'android/native/nvn/backend_vulkan.c'
FIXTURE = ROOT / 'android/tests/fixtures/ballot_gpu_test.spv'
DRIVER = r'''
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "w32.inc"
int main(int argc, char **argv) {
    if (argc < 3) return 8;
    FILE *f = fopen(argv[1], "rb"); if (!f) return 9; fseek(f, 0, SEEK_END); long b = ftell(f); fseek(f, 0, SEEK_SET);
    uint32_t *w = malloc((size_t)b); if (fread(w, 1, (size_t)b, f) != (size_t)b) return 9; fclose(f);
    uint32_t *o = NULL; size_t on = 0; int r = nvn_spv_warp32(w, (size_t)b / 4, &o, &on);
    printf("%d\n", r);
    if (r > 0) { FILE *g = fopen(argv[2], "wb"); fwrite(o, 4, on, g); fclose(g); }
    free(o); free(w); return 0;
}
'''


def insts(blob):
    w = struct.unpack('<%dI' % (len(blob) // 4), blob); i = 5; out = []
    while i < len(w):
        n = w[i] >> 16
        if not n: raise ValueError('zero-length instruction')
        out.append((w[i] & 0xffff, w[i + 1:i + n])); i += n
    return out


def main():
    ap = argparse.ArgumentParser(); ap.add_argument('--negative-control', action='store_true'); args = ap.parse_args()
    if os.name != 'nt':
        raise SystemExit('This acceptance runner requires Windows ARM64/MSVC.')
    src = SOURCE.read_text('utf8')
    a = src.index('// ---- nvn_spv_warp32 begin'); b = src.index('// ---- nvn_spv_warp32 end ----')
    block = src[a:b]
    if args.negative_control:
        old = 'W32_EMIT(t); W32_EMIT(c31);\n            count++; p += len; continue;'
        if old not in block: raise SystemExit('negative-control anchor missing')
        block = block.replace(old, 'W32_EMIT(t); W32_EMIT(c5);\n            count++; p += len; continue;')
    vcvars = Path('C:/Program Files/Microsoft Visual Studio/18/Community/VC/Auxiliary/Build/vcvarsall.bat')
    scratch = Path(os.environ.get('TMPDIR', str(Path.home() / 'AppData/Local/hermes/cache/scratch'))); scratch.mkdir(parents=True, exist_ok=True)
    failures = []
    with tempfile.TemporaryDirectory(prefix='spv-w32-', dir=scratch) as work:
        work = Path(work)
        (work / 'w32.inc').write_text(block, 'utf8'); (work / 't.c').write_text(DRIVER, 'utf8')
        (work / 'b.cmd').write_text('@call "' + str(vcvars) + '" arm64 >nul\r\n@if errorlevel 1 exit /b 3\r\n@cl /nologo /O2 /std:c11 /utf-8 /W3 /WX /wd4996 "' + str(work / 't.c') + '" /Fe:"' + str(work / 't.exe') + '" /Fo:"' + str(work / 't.obj') + '"\r\n', 'utf8')
        q = subprocess.run(['cmd.exe', '/d', '/c', str(work / 'b.cmd')], cwd=work, capture_output=True, text=True)
        if q.returncode:
            print(q.stdout + q.stderr); raise SystemExit(q.returncode)
        q = subprocess.run([str(work / 't.exe'), str(FIXTURE), str(work / 'o.spv')], capture_output=True, text=True)
        sites = int(q.stdout.strip() or -9)
        if sites != 6: failures.append('sites_%d' % sites)
        out = insts((work / 'o.spv').read_bytes()) if sites > 0 else []
        ops = [op for op, _ in out]
        if 339 in ops: failures.append('ballot_left')
        if ops.count(360) != 8: failures.append('reductions_%d' % ops.count(360))
        consts = {x[1]: x[2] for op, x in out if op == 43 and len(x) == 3}
        cons = [x for op, x in out if op == 80 and len(x) == 6]
        if len(cons) != 4 or any(consts.get(x[3]) != 0 or x[3] != x[4] or x[4] != x[5] for x in cons): failures.append('construct_shape')
        lane = {x[0] for op, x in out if op == 71 and len(x) >= 3 and x[1] == 11 and x[2] == 41}
        loads = {x[1]: i for i, (op, x) in enumerate(out) if op == 61 and x[2] in lane}
        masked = [i for t, i in loads.items() if out[i + 1][0] == 199 and out[i + 1][1][2] == t and consts.get(out[i + 1][1][3]) == 31]
        if len(masked) != 2: failures.append('lane_mask_%d' % len(masked))
        sdk = sorted(Path('C:/VulkanSDK').glob('*/Bin/spirv-val.exe'))
        val = None
        if sdk and sites > 0:
            v = subprocess.run([str(sdk[-1]), '--target-env', 'vulkan1.1', str(work / 'o.spv')], capture_output=True, text=True)
            val = v.returncode
            if v.returncode: failures.append('spirv_val'); print(v.stdout + v.stderr)
    print(json.dumps({'sites': sites, 'failures': failures, 'spirv_val': val, 'negative_control': args.negative_control}))
    raise SystemExit(bool(failures))


if __name__ == '__main__':
    main()
