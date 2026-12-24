#!/usr/bin/env python3
"""池表复用槽自己旧内容（rp_gmem.h gm_inherit_self）：非上一槽被 gm_take 选中时，同范围同偏移的热片直接沿用。

期望手算。复用槽旧片表（1..5）：
  p1 g0x1000 c0xA000 0x100 @0x100（未布防、有日志游标）
  p2 g0x2000 c0xB000 0x200 @0x200
  p3 g0x3000 c0xD000 0x100 @0x400（cpu 变过）
  p4 g0x4000 c0xE000 0x100 @0（冷片）
  p5 g0x5000 c0xF000 0x100 @0x500
新片表（gm_plan 之后）：
  v1 g0x1000 c0xA000 0x100 @0x100  v2 g0x2000 c0xB000 0x200 @0x900（偏移变了）
  v4 g0x3000 c0xD000 0x100 @0x400  v5 g0x4000 c0xE000 0x100 @0x500（旧片冷）
  v6 g0x5000 c0x10000 0x100 @0x600（cpu 变了）
① 只继承 v1：inherit 置 1，unarmed / log_ok / log_id / log_cur / log_span 原样沿用；旧日志游标不能改成别的
② v2 偏移变、v4 CPU 地址变、v5 旧片冷、v6 范围变：都不继承
③ 次数 1，继承字节 0x100
④ 空输入返回 0
⑤ 负对照：偏移不比较 → v2 也继承（次数变 2，红）；不拷日志游标 → log_ok/id/cur 红
"""
import re, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
HDR = ROOT / "graphics/nvn/replay/rp_gmem.h"
bad = 0
def ck(what, ok):
    global bad
    print(("✓ " if ok else "✗ ") + what); bad += not ok

def parts(src):
    out = []
    for pat in (r"enum \{\n    GM_ENTRIES.*?static uint64_t gm_serial;\n",
                r"static int gm_same\(.*?\n}\n",
                r"enum \{ GMS_CALL.*?GMS_N \};\nstatic uint64_t gms\[GMS_N\], gms_at;\n",
                r"static int gm_inherit_self\(.*?\n}\n"):
        m = re.search(pat, src, re.S)
        if not m: return None
        out.append(m.group(0))
    return "\n".join(out)

DRIVER = r"""
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
struct rp_pool_range { uint64_t guest, cpu, bytes; };
typedef struct buf_s *nvn_gpu_buf; typedef void *nvn_gpu_cmd;
@BODY@
static struct gm_piece P(uint64_t g, uint64_t c, uint64_t b, uint32_t off) { struct gm_piece v = {0}; v.r = (struct rp_pool_range){g, c, b}; v.offset = off; return v; }
int main(void) {
    static struct gm_piece pp[8], sp[8];
    pp[1] = P(0x1000, 0xA000, 0x100, 0x100); pp[1].unarmed = 1; pp[1].log_ok = 1; pp[1].log_id = 7; pp[1].log_cur = 9; pp[1].log_span = (const void *)0x1234;
    pp[2] = P(0x2000, 0xB000, 0x200, 0x200);
    pp[3] = P(0x3000, 0xC000, 0x100, 0x400);
    pp[4] = P(0x4000, 0xE000, 0x100, 0);
    pp[5] = P(0x5000, 0xF000, 0x100, 0x500);
    sp[1] = P(0x1000, 0xA000, 0x100, 0x100);
    sp[2] = P(0x2000, 0xB000, 0x200, 0x900);
    sp[3] = P(0x3000, 0xD000, 0x100, 0x400);
    sp[4] = P(0x4000, 0xE000, 0x100, 0x500);
    sp[5] = P(0x5000, 0x10000, 0x100, 0x600);
    struct gm_slot s = {0}; s.pieces = sp; s.count = 5;
    int n = gm_inherit_self(&s, pp, 5);
    printf("n %d\ninh", n); for (int j = 1; j <= 5; j++) printf(" %d", sp[j].inherit); printf("\n");
    printf("p1 %d %d %llu %llu %p\n", sp[1].unarmed, sp[1].log_ok, (unsigned long long)sp[1].log_id, (unsigned long long)sp[1].log_cur, sp[1].log_span);
    printf("b %llu %llu\n", (unsigned long long)gms[GMS_INH], (unsigned long long)gms[GMS_INH_B]);
    printf("zero %d\n", gm_inherit_self(&s, NULL, 0));
    return 0;
}
"""
WANT = {"n": "1", "inh": "1 0 0 0 0", "p1": "1 1 7 9 0x1234",
        "b": "1 256", "zero": "0"}

def run(body):
    with tempfile.TemporaryDirectory() as td:
        t = Path(td); (t / "d.c").write_text(DRIVER.replace("@BODY@", body))
        cc = subprocess.run(["cc", "-O1", "-o", str(t / "d"), str(t / "d.c")], capture_output=True, text=True)
        if cc.returncode: print(cc.stderr[-2000:]); return None
        out = subprocess.run([str(t / "d")], capture_output=True, text=True, timeout=30).stdout
        return {l.split(" ", 1)[0]: (l.split(" ", 1)[1] if " " in l else "") for l in out.splitlines()}

src = HDR.read_text(); body = parts(src)
ck("从 rp_gmem.h 抽出结构与 gm_inherit_self", body is not None)
r = run(body) if body else None
ck("编译并跑起", r is not None)
if r:
    for k, w in WANT.items(): ck(f"{k}：期望「{w}」读到「{r.get(k)}」", r.get(k) == w)
print("【负对照开始】", flush=True)
m1, n1 = re.subn(r" \|\| pv->offset != v->offset", "", body or "")
r1 = run(m1) if n1 == 1 else None
ck(f"⑤a 负对照：不比较偏移 → inh 红（变异体「{r1 and r1.get('inh')}」）", r1 is not None and r1.get("inh") != WANT["inh"])
m2, n2 = re.subn(r"\n        v->log_ok = pv->log_ok; v->log_id = pv->log_id; v->log_cur = pv->log_cur; v->log_span = pv->log_span;", "", body or "")
r2 = run(m2) if n2 == 1 else None
ck(f"⑤b 负对照：不拷日志游标 → p1 红（变异体「{r2 and r2.get('p1')}」）", r2 is not None and r2.get("p1") != WANT["p1"])
print("【负对照结束】", flush=True)
print("全部通过" if not bad else f"有 {bad} 项红")
sys.exit(1 if bad else 0)
