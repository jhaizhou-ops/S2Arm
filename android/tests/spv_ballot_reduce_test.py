# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Execute the production ballot -> subgroup-reduction rewrite on Windows ARM64/MSVC: the block between the
"nvn_spv_ballot begin" / "nvn_spv_ballot end" markers is extracted verbatim from android/native/nvn/backend_vulkan.c.

The C rewrite must produce byte-identical output to the reference (spv_ballot_reduce_ref.py, the version whose output was checked
bit-exact against subgroupBallot on an Adreno 640: 24576 words, 0 mismatches; negative control 12288 mismatches). Fixture:
fixtures/ballot_gpu_test.spv, compiled from fixtures/ballot_gpu_test.comp (uniform / divergent flow, dynamic and constant word index).
--negative-control compares against the reference with the 32-lane group condition removed: the comparison must then fail.
"""
from pathlib import Path
import argparse, json, os, struct, subprocess, sys, tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SOURCE = ROOT / 'android/native/nvn/backend_vulkan.c'
FIXTURE = HERE / 'fixtures/ballot_gpu_test.spv'
sys.path.insert(0, str(HERE))
import spv_ballot_reduce_ref as ref

HARNESS = r'''
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
NVN_BLOCK
int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb"); if (!f) return 2;
    fseek(f, 0, SEEK_END); long s = ftell(f); fseek(f, 0, SEEK_SET);
    uint32_t *w = (uint32_t *)malloc((size_t)s); if (fread(w, 1, (size_t)s, f) != (size_t)s) return 2; fclose(f);
    int had = nvn_spv_has_ballot(w, (size_t)s / 4);
    uint32_t *o = NULL; size_t n = 0; int r = nvn_spv_ballot_to_reduce(w, (size_t)s / 4, &o, &n);
    int after = r > 0 ? nvn_spv_has_ballot(o, n) : -1;
    printf("{\"had_ballot\": %d, \"rewritten\": %d, \"words\": %u, \"ballot_after\": %d}\n", had, r, (unsigned)n, after);
    if (r > 0) { FILE *g = fopen(argv[2], "wb"); fwrite(o, 4, n, g); fclose(g); }
    uint32_t bad[3] = {0x07230203u, 0x00010000u, 0};   /* not a module: must be refused, not rewritten */
    uint32_t *x = NULL; size_t xn = 0;
    printf("{\"tiny_module\": %d}\n", nvn_spv_ballot_to_reduce(bad, 3, &x, &xn));
    return 0;
}
'''


def count_op(blob, opcode):
    w = struct.unpack('<%dI' % (len(blob) // 4), blob); p = 5; c = 0
    while p < len(w):
        n = w[p] >> 16
        if not n: return -1
        c += (w[p] & 0xffff) == opcode; p += n
    return c


def main():
    ap = argparse.ArgumentParser(); ap.add_argument('--negative-control', action='store_true'); args = ap.parse_args()
    if os.name != 'nt':
        raise SystemExit('This acceptance runner requires Windows ARM64/MSVC.')
    vcvars = Path('C:/Program Files/Microsoft Visual Studio/18/Community/VC/Auxiliary/Build/vcvarsall.bat')
    scratch = Path(os.environ.get('TMPDIR', str(Path.home() / 'AppData/Local/hermes/cache/scratch'))); scratch.mkdir(parents=True, exist_ok=True)
    failures = []
    with tempfile.TemporaryDirectory(prefix='spv-ballot-', dir=scratch) as work:
        work = Path(work)
        c = work / 'h.c'; exe = work / 'h.exe'; out = work / 'out.spv'
        src_text = SOURCE.read_text('utf8')
        b, e = src_text.index('// ---- nvn_spv_ballot begin'), src_text.index('// ---- nvn_spv_ballot end ----')
        c.write_text(HARNESS.replace('NVN_BLOCK', src_text[b:e]), 'utf8')
        (work / 'b.cmd').write_text('@call "' + str(vcvars) + '" arm64 >nul\r\n@if errorlevel 1 exit /b 3\r\n@cl /nologo /O2 /std:c11 /utf-8 /W3 "' + str(c) + '" /Fe:"' + str(exe) + '" /Fo:"' + str(work / 'h.obj') + '"\r\n', 'utf8')
        b = subprocess.run(['cmd.exe', '/d', '/c', str(work / 'b.cmd')], cwd=work, capture_output=True, text=True)
        if b.returncode:
            print(b.stdout + b.stderr); raise SystemExit(b.returncode)
        r = subprocess.run([str(exe), str(FIXTURE), str(out)], capture_output=True, text=True)
        lines = [json.loads(l) for l in r.stdout.splitlines() if l.startswith('{')]
        res = {**lines[0], **lines[1]}
        src = FIXTURE.read_bytes()
        ref.NEGATIVE_CONTROL = args.negative_control
        expect, n_ref = ref.rewrite(src)
        ref.NEGATIVE_CONTROL = False
        got = out.read_bytes() if out.is_file() else b''
        if res['had_ballot'] != 1: failures.append('fixture_has_no_ballot')
        if res['rewritten'] != n_ref or n_ref != 4: failures.append('rewrite_count %s vs %s' % (res['rewritten'], n_ref))
        if res['ballot_after'] != 0: failures.append('ballot_left_after_rewrite')
        if count_op(got, 360) < 4: failures.append('reductions_missing')
        if got != expect: failures.append('not_byte_identical_to_reference')
        if res['tiny_module'] != -1: failures.append('malformed_module_not_refused')
        val = Path('C:/VulkanSDK/1.4.363.0/Bin/spirv-val.exe')
        if val.is_file() and got:
            v = subprocess.run([str(val), '--target-env', 'vulkan1.1', str(out)], capture_output=True, text=True)
            res['spirv_val'] = v.returncode
            if v.returncode: failures.append('spirv_val_failed')
    print(json.dumps({'cases': 6, 'failures': failures, 'negative_control': args.negative_control, **res}))
    raise SystemExit(bool(failures))


if __name__ == '__main__':
    main()
