# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Execute the production fragment quad-shuffle emulation (android/native/nvn/backend_vulkan.c, nvn_spv_frag_quad block) on Windows ARM64/MSVC.

The fixture is a minimal fragment module assembled here (no game data): it reads FragCoord.x, and shuffles it from lane ^ 2 using
SubgroupLocalInvocationId, as the shipped shaders' SHFL.BFLY helper does. Checks: 2 sites; no Shuffle and no lane-builtin load left;
fine derivatives emitted; the neighbour sign is +1 on even pixels (Select ... +1.0, -1.0); spirv-val accepts it when the Vulkan SDK is installed.
--negative-control swaps the sign constants in memory: the sign check must then fail.
"""
from pathlib import Path
import argparse, json, os, struct, subprocess, tempfile

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'android/native/nvn/backend_vulkan.c'


def inst(op, *ops):
    return [((len(ops) + 1) << 16) | op, *ops]


def string(s):
    b = s.encode() + b'\0'; b += b'\0' * (-len(b) % 4)
    return list(struct.unpack('<%dI' % (len(b) // 4), b))


def fixture():
    (VOID, FN, F32, U32, V4, PIN4, PINU, POUTF, C2, C3, MAIN, LBL, FC, LANE, OUT, L, X, V, FX, S) = range(1, 21)
    code = []
    code += inst(17, 1) + inst(17, 61) + inst(17, 65)
    code += inst(14, 0, 1)
    code += inst(15, 4, MAIN, *string('main'), FC, LANE, OUT)
    code += inst(16, MAIN, 7)
    code += inst(71, FC, 11, 15) + inst(71, LANE, 11, 41) + inst(71, LANE, 14) + inst(71, OUT, 30, 0)   # 14 = Flat（片元整数输入必须）
    code += inst(19, VOID) + inst(33, FN, VOID) + inst(22, F32, 32) + inst(21, U32, 32, 0) + inst(23, V4, F32, 4)
    code += inst(32, PIN4, 1, V4) + inst(32, PINU, 1, U32) + inst(32, POUTF, 3, F32)
    code += inst(43, U32, C2, 2) + inst(43, U32, C3, 3)
    code += inst(59, PIN4, FC, 1) + inst(59, PINU, LANE, 1) + inst(59, POUTF, OUT, 3)
    code += inst(54, VOID, MAIN, 0, FN) + inst(248, LBL)
    code += inst(61, U32, L, LANE) + inst(198, U32, X, L, C2)
    code += inst(61, V4, V, FC) + inst(81, F32, FX, V, 0)
    code += inst(345, F32, S, C3, FX, X)
    code += inst(62, OUT, S) + inst(253) + inst(56)
    return struct.pack('<%dI' % (5 + len(code)), 0x07230203, 0x00010300, 0, 21, 0, *code)


DRIVER = r'''
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fq.inc"
int main(int argc, char **argv) {
    if (argc < 3) return 8;
    FILE *f = fopen(argv[1], "rb"); if (!f) return 9; fseek(f, 0, SEEK_END); long b = ftell(f); fseek(f, 0, SEEK_SET);
    uint32_t *w = malloc((size_t)b); if (fread(w, 1, (size_t)b, f) != (size_t)b) return 9; fclose(f);
    uint32_t *o = NULL; size_t on = 0; int r = nvn_spv_frag_quad(w, (size_t)b / 4, &o, &on);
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
    block = src[src.index('// ---- nvn_spv_frag_quad begin'):src.index('// ---- nvn_spv_frag_quad end ----')]
    if args.negative_control:
        old = 'FQ_I5(FQ_SELECT, float_t, sx, ex, f1, fm1); FQ_I5(FQ_SELECT, float_t, sy, ey, f1, fm1);'
        if old not in block: raise SystemExit('negative-control anchor missing')
        block = block.replace(old, 'FQ_I5(FQ_SELECT, float_t, sx, ex, fm1, f1); FQ_I5(FQ_SELECT, float_t, sy, ey, fm1, f1);')
    vcvars = Path('C:/Program Files/Microsoft Visual Studio/18/Community/VC/Auxiliary/Build/vcvarsall.bat')
    scratch = Path(os.environ.get('TMPDIR', str(Path.home() / 'AppData/Local/hermes/cache/scratch'))); scratch.mkdir(parents=True, exist_ok=True)
    failures = []; val = None
    with tempfile.TemporaryDirectory(prefix='spv-fq-', dir=scratch) as work:
        work = Path(work)
        (work / 'fq.inc').write_text(block, 'utf8'); (work / 't.c').write_text(DRIVER, 'utf8'); (work / 'in.spv').write_bytes(fixture())
        (work / 'b.cmd').write_text('@call "' + str(vcvars) + '" arm64 >nul\r\n@if errorlevel 1 exit /b 3\r\n@cl /nologo /O2 /std:c11 /utf-8 /W3 /WX /wd4996 "' + str(work / 't.c') + '" /Fe:"' + str(work / 't.exe') + '" /Fo:"' + str(work / 't.obj') + '"\r\n', 'utf8')
        q = subprocess.run(['cmd.exe', '/d', '/c', str(work / 'b.cmd')], cwd=work, capture_output=True, text=True)
        if q.returncode:
            print(q.stdout + q.stderr); raise SystemExit(q.returncode)
        sdk = sorted(Path('C:/VulkanSDK').glob('*/Bin/spirv-val.exe'))
        if sdk:
            v = subprocess.run([str(sdk[-1]), '--target-env', 'vulkan1.1', str(work / 'in.spv')], capture_output=True, text=True)
            if v.returncode: failures.append('fixture_invalid'); print(v.stdout + v.stderr)
        q = subprocess.run([str(work / 't.exe'), str(work / 'in.spv'), str(work / 'o.spv')], capture_output=True, text=True)
        sites = int(q.stdout.strip() or -9)
        if sites != 2: failures.append('sites_%d' % sites)
        out = insts((work / 'o.spv').read_bytes()) if sites > 0 else []
        ops = [op for op, _ in out]
        if 345 in ops: failures.append('shuffle_left')
        lane = {a[0] for op, a in out if op == 71 and len(a) >= 3 and a[1] == 11 and a[2] == 41}
        if any(op == 61 and a[2] in lane for op, a in out): failures.append('lane_load_left')
        if ops.count(210) < 1 or ops.count(211) < 1: failures.append('no_fine_derivatives')
        consts = {a[1]: a[2] for op, a in out if op == 43 and len(a) == 3}
        sel = [a for op, a in out if op == 169 and consts.get(a[3]) in (0x3f800000, 0xbf800000) and consts.get(a[4]) in (0x3f800000, 0xbf800000)]
        if len(sel) != 2 or any(consts[a[3]] != 0x3f800000 for a in sel): failures.append('sign_even_not_plus_one')
        if sdk and sites > 0:
            v = subprocess.run([str(sdk[-1]), '--target-env', 'vulkan1.1', str(work / 'o.spv')], capture_output=True, text=True)
            val = v.returncode
            if v.returncode: failures.append('spirv_val'); print(v.stdout + v.stderr)
    print(json.dumps({'sites': sites, 'failures': failures, 'spirv_val': val, 'negative_control': args.negative_control}))
    raise SystemExit(bool(failures))


if __name__ == '__main__':
    main()
