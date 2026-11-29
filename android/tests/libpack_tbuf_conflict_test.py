# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Execute the production libpack buffer-texture conflict check (android/native/gfx_plat/nvk_shader.c) on Windows ARM64/MSVC.

cs_live_tex_target / cs_libpack_tbuf_conflict are extracted verbatim; only replay state (rp_S), the texture registry lookup and the
types they touch are stubbed. A shipped compute program that declares a slot non-buffer while the game has a buffer texture bound
there must be rejected (11-25 SM-A9080: compute slot 136, 65536x1 integer buffer, declared 2D, white light radius).
--negative-control removes the buffer comparison in memory: the conflict cases must then fail.
"""
from pathlib import Path
import argparse, json, os, re, subprocess, tempfile

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'android/native/gfx_plat/nvk_shader.c'


def body(source, name):
    m = re.search(r'\bstatic\s+int\s+' + name + r'\s*\([^;{}]*\)\s*\{', source)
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
#define RP_NTEX 256
enum { RP_PROG_STAGES = 3, RP_PROG_ENT_MAX = 128 };
enum { NVN_RB_TEX = 3, NVN_RB_IMG = 4, NVN_TEXTURE_TARGET_2D = 1, NVN_TEXTURE_TARGET_BUFFER = 10 };
typedef struct { uint8_t src_kind; uint16_t src_reg; } nvn_gpu_layout_ent;
struct rp_prog { nvn_gpu_layout_ent ent[RP_PROG_STAGES][RP_PROG_ENT_MAX]; uint8_t dtt[RP_PROG_STAGES][RP_PROG_ENT_MAX]; uint32_t nent[RP_PROG_STAGES]; };
typedef struct { struct { uint32_t target; } d; } tex_t;
typedef struct { uint8_t set_target, target; } view_t;
static struct { uint64_t tex[6][RP_NTEX], img[6][32]; int tex_base; } rp_S;
static int reg_target[64], reg_view_target[64], reg_ok[64];
static int rp_tex_snap_by_id(int id, tex_t *t, view_t *v, int *hv) {
    if (id < 0 || id >= 64 || !reg_ok[id]) return 0;
    t->d.target = (uint32_t)reg_target[id]; *hv = reg_view_target[id] >= 0; v->set_target = (uint8_t)(*hv); v->target = (uint8_t)(*hv ? reg_view_target[id] : 0);
    return 1;
}
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL case %d line %d: %s\n", test, __LINE__, #x); return 1; } } while (0)
'''

MAIN = r'''
int main(int argc, char **argv) {
    int test = argc > 1 ? atoi(argv[1]) : -1;
    static struct rp_prog p; memset(&p, 0, sizeof p); memset(reg_view_target, -1, sizeof reg_view_target);
    rp_S.tex_base = 0;
    reg_ok[5] = 1; reg_target[5] = NVN_TEXTURE_TARGET_BUFFER;      /* the light-list buffer texture */
    reg_ok[6] = 1; reg_target[6] = NVN_TEXTURE_TARGET_2D;
    p.nent[0] = 2; p.ent[0][0].src_kind = NVN_RB_TEX; p.ent[0][0].src_reg = 3;   /* an ordinary 2D slot */
    rp_S.tex[5][3] = 6;
    p.ent[0][1].src_kind = NVN_RB_TEX; p.ent[0][1].src_reg = 136;
    switch (test) {
    case 0: /* separate-table slot 136 bound to a buffer, declared 2D: conflict */
        rp_S.tex[5][136] = 5; p.dtt[0][0] = NVN_TEXTURE_TARGET_2D + 1; p.dtt[0][1] = NVN_TEXTURE_TARGET_2D + 1;
        CHECK(cs_libpack_tbuf_conflict(&p) == 1); break;
    case 1: /* declared as a texel buffer: fine */
        rp_S.tex[5][136] = 5; p.dtt[0][1] = NVN_TEXTURE_TARGET_BUFFER + 1;
        CHECK(cs_libpack_tbuf_conflict(&p) == 0); break;
    case 2: /* live texture is 2D: fine */
        rp_S.tex[5][136] = 6; p.dtt[0][1] = NVN_TEXTURE_TARGET_2D + 1;
        CHECK(cs_libpack_tbuf_conflict(&p) == 0); break;
    case 3: /* the bound view overrides the target to BUFFER: conflict */
        reg_view_target[6] = NVN_TEXTURE_TARGET_BUFFER; rp_S.tex[5][136] = 6; p.dtt[0][1] = NVN_TEXTURE_TARGET_2D + 1;
        CHECK(cs_libpack_tbuf_conflict(&p) == 1); break;
    case 4: /* slots 32..39 read the image handle table, as rp_dispatch does */
        p.ent[0][1].src_reg = 34; rp_S.img[5][2] = 5; p.dtt[0][1] = NVN_TEXTURE_TARGET_2D + 1;
        CHECK(cs_libpack_tbuf_conflict(&p) == 1); break;
    case 5: /* texture not resolvable: no claim */
        rp_S.tex[5][136] = 40; p.dtt[0][1] = NVN_TEXTURE_TARGET_2D + 1;
        CHECK(cs_libpack_tbuf_conflict(&p) == 0); break;
    case 6: /* declaration unknown (0) or non-texture entries are not judged */
        rp_S.tex[5][136] = 5; p.dtt[0][1] = 0; p.ent[0][0].src_kind = NVN_RB_IMG; p.dtt[0][0] = NVN_TEXTURE_TARGET_2D + 1; rp_S.tex[5][3] = 5;
        CHECK(cs_libpack_tbuf_conflict(&p) == 0); break;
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
    funcs = body(src, 'cs_live_tex_target') + '\n' + body(src, 'cs_libpack_tbuf_conflict')
    if args.negative_control:
        funcs = funcs.replace('== NVN_TEXTURE_TARGET_BUFFER) return 1;', '== -2) return 1;')
    vcvars = Path('C:/Program Files/Microsoft Visual Studio/18/Community/VC/Auxiliary/Build/vcvarsall.bat')
    scratch = Path(os.environ.get('TMPDIR', str(Path.home() / 'AppData/Local/hermes/cache/scratch'))); scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='libpack-tbuf-', dir=scratch) as work:
        work = Path(work); c = work / 't.c'; exe = work / 't.exe'
        c.write_text(PRELUDE + funcs + MAIN, 'utf8')
        (work / 'b.cmd').write_text('@call "' + str(vcvars) + '" arm64 >nul\r\n@if errorlevel 1 exit /b 3\r\n@cl /nologo /O2 /std:c11 /utf-8 "' + str(c) + '" /Fe:"' + str(exe) + '" /Fo:"' + str(work / 't.obj') + '"\r\n', 'utf8')
        b = subprocess.run(['cmd.exe', '/d', '/c', str(work / 'b.cmd')], cwd=work, capture_output=True, text=True)
        if b.returncode:
            print(b.stdout + b.stderr); raise SystemExit(b.returncode)
        failures = []
        for i in range(7):
            r = subprocess.run([str(exe), str(i)], capture_output=True, text=True)
            if r.returncode: failures.append(i); print(r.stderr.strip())
    print(json.dumps({'cases': 7, 'failures': failures, 'negative_control': args.negative_control, 'production_functions_executed': 2}))
    raise SystemExit(bool(failures))


if __name__ == '__main__':
    main()
