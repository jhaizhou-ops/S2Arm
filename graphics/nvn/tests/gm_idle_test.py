#!/usr/bin/env python3
"""裸池表闲槽放缓冲（rp_gmem.h gm_trim，由 gm_take 调）：加载时涨到 8 个槽，之后只轮着用几个，闲着的不再各占一整份热数据。

期望全部手算。每步 = 一次建表：次序加一，取槽（避开上一槽），没缓冲就建，栅栏 = 步号。GPU 落后 3 步（第 n 步时栅栏 ≤ n-3 的做完）。
① 开头 8 个槽都有缓冲，次序 1–8，都已做完。之后第 9 步起在途的总是前两步 → 只轮着用 3 个槽。
② 第 240 步还是 8 份：最老的闲槽次序 ≥ 4（1–3 号槽第 9–11 步就被取走），240 - 4 < 240。第 260 步剩 3 份，放了 5 份；再走到 2000 步仍是 3 份，没有再建。
③ 放掉的槽再用到：一次占住 5 个槽（栅栏不放行）→ 重建 2 份以上，取到的都有缓冲。
④ 任何一步都没放过：在途的槽、上一槽、这次取的槽；放时底本都清过。
⑤ 上一槽闲得再久也不放：所有栅栏做完后次序跳 1000，上一槽的缓冲还在。
⑥ 负对照：不看次序 → 第 240 步就不是 8 份，红；不看栅栏 → 放了在途的，红；不避上一槽 → ⑤ 红。
"""
import re, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
src = (ROOT / "graphics/nvn/replay/rp_gmem.h").read_text()
bad = 0
def ck(what, ok):
    global bad
    print(("✓ " if ok else "✗ ") + what); bad += not ok

def grab(pat):
    m = re.search(pat, src, re.S)
    return m.group(0) if m else None

trim = grab(r"enum \{ GM_IDLE = \d+ \};\nstatic void gm_trim\(.*?\n}\n")
take = grab(r"static struct gm_slot \*gm_take\(.*?\n}\n")

DRIVER = r"""
#include <stdint.h>
#include <stdio.h>
#include <stddef.h>
enum { GM_SLOTS_MAX = 8 };
typedef struct buf { int live; } *nvn_gpu_buf;
struct gm_slot { nvn_gpu_buf buf; uint64_t fence, serial, capacity; int cleared, count; struct { struct { uint64_t guest; } r; } pieces[1]; };
static struct gm_slot gm_slots[GM_SLOTS_MAX];
static int gm_nslots = GM_SLOTS_MAX;
static uint64_t gm_serial, done;
static struct buf pool[4096]; static int made, freed, wrong; static const struct gm_slot *prev_slot;
static int rp_fence_done(uint64_t f) { return f <= done; }
// 记热度那段要的桩：片数都是 0，只核读的槽有缓冲
enum { GM_TABLE = 0 };
static struct { struct { uint64_t guest; } r; uint64_t seen; } gm_history[1]; static int gm_count;
#define gm_same(a, b) 0
static uint8_t *nvn_gpu_buf_cpu(nvn_gpu_buf b) { static uint8_t z; if (!b || !b->live) wrong++; return &z; }
static void gm_clear_base(struct gm_slot *s) { s->cleared = 1; }
static uint64_t busy[GM_SLOTS_MAX];   // 驱动自己记的在途栅栏：不看被测代码改过的 s->fence
static void nvn_gpu_buf_release(nvn_gpu_buf b, void *x, void *y) {
    (void)x; (void)y; freed++;
    for (int i = 0; i < GM_SLOTS_MAX; i++) if (gm_slots[i].buf == b) {
        if (!b->live || !gm_slots[i].cleared || busy[i] > done || &gm_slots[i] == prev_slot) wrong++;
        b->live = 0; return; }
    wrong++;
}
@BODY@
static void make(struct gm_slot *s) { s->buf = &pool[made++]; s->buf->live = 1; s->capacity = 1; }
static int have(void) { int n = 0; for (int i = 0; i < GM_SLOTS_MAX; i++) n += gm_slots[i].buf != NULL; return n; }
static void use(struct gm_slot *s) {
    if (!s) { wrong++; return; }
    if (!s->buf) make(s);
    if (!s->buf->live) wrong++;
    s->cleared = 0; s->serial = gm_serial; s->fence = busy[s - gm_slots] = gm_serial; prev_slot = s;
}
static void step(uint64_t lag) { gm_serial++; if (lag) done = gm_serial > lag ? gm_serial - lag : 0; use(gm_take(prev_slot)); }
int main(void) {
    for (int i = 0; i < 8; i++) { gm_serial++; use(&gm_slots[i]); }
    while (gm_serial < 240) step(3);
    printf("loaded %d\n", have());
    while (gm_serial < 260) step(3);
    printf("idle %d %d\n", have(), freed);
    int m = made; while (gm_serial < 2000) step(3);
    printf("steady %d %d\n", have(), made - m);
    m = made; for (int i = 0; i < 5; i++) step(0);
    printf("again %d\n", made - m >= 2 && have() >= 5);
    printf("wrong %d\n", wrong);
    done = gm_serial; gm_serial += 1000; const struct gm_slot *p = prev_slot; gm_take(p);
    printf("prev %d\n", p->buf != NULL);
    return 0;
}
"""
WANT = {"loaded": "8", "idle": "3 5", "steady": "3 0", "again": "1", "wrong": "0", "prev": "1"}

def run(body):
    with tempfile.TemporaryDirectory() as td:
        t = Path(td); (t / "d.c").write_text(DRIVER.replace("@BODY@", body))
        cc = subprocess.run(["cc", "-O1", "-o", str(t / "d"), str(t / "d.c")], capture_output=True, text=True)
        if cc.returncode: print(cc.stderr[-2000:]); return None
        out = subprocess.run([str(t / "d")], capture_output=True, text=True, timeout=30).stdout
        return dict(l.split(" ", 1) for l in out.splitlines())

ck("从 rp_gmem.h 抽出 gm_trim 与 gm_take", trim is not None and take is not None)
r = run(trim + take) if trim and take else None
ck("编译并跑起", r is not None)
if r:
    for k, w in WANT.items(): ck(f"{k}：期望「{w}」读到「{r.get(k)}」", r.get(k) == w)
print("【负对照开始】", flush=True)
for what, cut, key in (("不看次序", " || gm_serial - s->serial <= GM_IDLE", "loaded"), ("不看栅栏", " || s->fence", "wrong"), ("不避上一槽", " || s == a", "prev")):
    n = (trim or "").count(cut)
    b = (trim or "").replace(cut, "")
    if key == "wrong": b = b.replace("GM_IDLE = 240", "GM_IDLE = 1")   # 在途的槽都是新用的：不看栅栏要把门槛降到 1 才碰得到
    r1 = run(b + take) if n == 1 else None
    ck(f"⑥ 负对照：{what} → {key} 红（读到「{r1 and r1.get(key)}」）", r1 is not None and r1.get(key) != WANT[key])
if trim: r2 = run(trim.replace("GM_IDLE = 240", "GM_IDLE = 1") + take); ck(f"⑥ 门槛降到 1、栅栏照看 → 仍没放错（读到「{r2 and r2.get('wrong')}」）", r2 is not None and r2.get("wrong") == "0")
print("【负对照结束】", flush=True)
print("全部通过" if not bad else f"有 {bad} 项红")
sys.exit(1 if bad else 0)
