// SPDX-License-Identifier: Apache-2.0
// 只由 rp_draw.c 包含。NVN_RB_GMEM / GMEML 回放沿用 GlobalToStorage 的二分查表和冷热协议。
// 表、访问位、写日志位、命中的数据在同一个 SSBO 内。差值指向表内偏移，绝不把 CPU 地址当 GPU 指针。
// 共享缓冲按提交轮换，栅栏完成前既不读反馈也不改写。所有状态只在提交线程触碰；唯一例外是写回回调 gm_writeback
// （完成回调线程，在栅栏发布之前跑：这期间 gm_take 不会把本槽交给提交线程改写），它只读槽、计数走原子。
#pragma once

enum {
    GM_ENTRIES = 1 << 13, GM_WORDS = 8, GM_TABLE = GM_ENTRIES * GM_WORDS * 4,
    GM_LOG = GM_TABLE + GM_ENTRIES / 8, GM_LOG_BYTES = GM_ENTRIES / 8,
    GM_HEADER = GM_LOG + GM_LOG_BYTES, GM_PIECE_MAX = 32 << 20, GM_SLOTS = 4, GM_SLOTS_MAX = 8
};
struct gm_piece {
    struct rp_pool_range r;
    uint32_t offset;
    uint8_t unarmed;
    uint8_t inherit;   // 内容已从上一槽按 GPU 拷来（gm_inherit），首次同步按页补脏，不整片重取
    uint8_t log_ok;    // 本片的脏页追加日志游标可用（nvn_dirty_log_*）；0 = 退回逐页核对
    uint64_t log_id, log_cur;
    const void *log_span;   // 本片所在的写跟踪范围（nvn_dirty_span，惰性取一次）
    uint64_t seen;
    uint64_t dirty, wmark, mapping;   // 本片内容对应的脏页戳 / 回放写记号 / 映射代际：复用槽与上一槽混用时各片各用各的
};
struct gm_slot {
    nvn_gpu_buf buf;
    uint64_t capacity, used, fence, sub, epoch, dirty, cpu_gen, buf_gen, mapping, wmark;   // wmark：上次同步完的写入记号（rp_write_mark，只给计数用）
    uint64_t wb_sub;   // 已经给哪一次提交挂过写回回调（同一次提交只挂一条）
    int count, unarmed;
    struct gm_piece *pieces;
    uint16_t *hot;   // 热片号（pieces 下标，升序；offset != 0 的片）：gm_sync 每笔都要扫，别遍历全部 14548 片
    int nhot;
    const struct gm_piece *plan_prev; int plan_prev_n;   // gm_plan 可沿用的上一份片表（复用槽自己的旧片表优先）
};
static struct gm_slot gm_slots[GM_SLOTS_MAX], *gm_current;
static int gm_nslots = GM_SLOTS;   // 在用的槽数：起步 4 个，全被本次提交占着时 gm_grow 加到至多 GM_SLOTS_MAX
static struct gm_piece *gm_history;
static struct gm_piece *gm_self;   // 本次被复用槽自己上一轮的片表（gm_plan 会原地改写 s->pieces，先留一份）
static int gm_count;
static uint64_t gm_serial;
// 每次池表同步都要的两块临时内存（池范围清单 192 KB、按段取游戏内存的中转），跨调用复用：
// 这么大的块 malloc / free 每次都直接 mmap / prctl / munmap（Android scudo 大块分配），回放线程上剖面约占 9%。
static struct rp_pool_range *gm_ranges;
static void *gm_tmp;
static size_t gm_tmp_cap;
static void *gm_scratch(size_t n) {
    if (n > gm_tmp_cap) {
        void *p = realloc(gm_tmp, n);
        if (!p) return NULL;
        gm_tmp = p; gm_tmp_cap = n;
    }
    return gm_tmp;
}

static void gm_reset(void) {
    for (int i = 0; i < GM_SLOTS_MAX; i++) {
        if (gm_slots[i].buf) nvn_gpu_buf_release(gm_slots[i].buf, NULL, NULL);
        free(gm_slots[i].pieces);
        free(gm_slots[i].hot);
    }
    memset(gm_slots, 0, sizeof gm_slots); gm_nslots = GM_SLOTS;
    free(gm_history); gm_history = NULL; free(gm_self); gm_self = NULL; gm_count = 0; gm_current = NULL; gm_serial = 0;
    free(gm_ranges); gm_ranges = NULL;
    free(gm_tmp); gm_tmp = NULL; gm_tmp_cap = 0;
}

static int gm_order(const void *a, const void *b) {
    const struct rp_pool_range *x = a, *y = b;
    if (x->guest != y->guest) return x->guest < y->guest ? -1 : 1;
    return x->bytes == y->bytes ? 0 : (x->bytes > y->bytes ? -1 : 1);
}
static int gm_same(const struct rp_pool_range *a, const struct rp_pool_range *b) {
    return a->guest == b->guest && a->cpu == b->cpu && a->bytes == b->bytes;
}

// 按实际地址复用热度，不跨池复用数据。大池切开，避免一次标量读取拖进数百 MiB。
// 向量读取最宽 16 字节，只能在自然边界切分；表放不下就增大粒度重算，禁止截断。
// 热数据合在一块共享缓冲里、按一个存储缓冲绑定交给着色器：总量上限就是设备的两条硬上限（描述符范围 maxStorageBufferRange、单次分配
//   maxMemoryAllocationSize，nvn_gpu_caps 的 max_ssbo_range / max_buf_bytes）取小，不另设固定预算。原先另卡 32 MiB（GM_LIMIT）：
//   一款大型 3D 游戏进局热数据 35–65 MB，超了就整笔跳过用裸全局内存的绘制 / 派发（一局 6501 笔，曝光归约、体积雾等输出一直是 0，整屏发白）。
//   GM_PIECE_MAX 只管单块粒度（切块步长上限、写回时单块长度核对），与总量无关
static uint64_t gm_budget(const nvn_gpu_caps *caps) {
    const uint64_t a = caps->max_ssbo_range, b = caps->max_buf_bytes;
    return a && b ? (a < b ? a : b) : a ? a : b;
}
static int gm_plan(struct gm_slot *s, struct rp_pool_range *p, int n, uint64_t limit) {
    // 池范围表在多数槽之间不变：同一份范围（按字节比）复用上次排好序的副本，省掉每次新槽对 7000+ 项的 qsort。
    static struct rp_pool_range *sorted; static int sorted_n, sorted_cap;
    if (n > sorted_cap) {
        struct rp_pool_range *np = realloc(sorted, (size_t)n * sizeof *np);
        if (np) { sorted = np; sorted_cap = n; sorted_n = 0; }
    }
    int same = sorted && n == sorted_n && n > 0 && memcmp(sorted, p, (size_t)n * sizeof *p) == 0;
    if (!same && sorted && n <= sorted_cap) {
        memcpy(sorted, p, (size_t)n * sizeof *p);
        qsort(sorted, (size_t)n, sizeof *sorted, gm_order);
        sorted_n = n;
    }
    if (sorted && n == sorted_n) p = sorted; else qsort(p, (size_t)n, sizeof *p, gm_order);
    for (uint64_t step = 64u << 10; step <= GM_PIECE_MAX; step *= 2) {
        int j = 0, k = 0, pk = 1;
        uint64_t end = 0;
        for (int i = 0; i < n && j < GM_ENTRIES; i++) {
            uint64_t a = p[i].guest, hi = a + p[i].bytes;
            if (!a || hi < a || (a | p[i].cpu | hi) & 15u) return 0;
            if (a < end) a = end;
            while (a < hi && j < GM_ENTRIES) {
                // 按 step 的整倍数切齐：GlobalToStorage 的 2 MiB 块提示只对「整块落在一个条目内」的块有效，
                //   不对齐的定长片不含完整块，提示永远用不上（着色器每个原始访问都走 13 步二分）。
                uint64_t pe = (a + step) & ~(step - 1);
                if (pe < a || pe > hi) pe = hi;
                uint64_t size = pe - a;
                if (++j == GM_ENTRIES) break;
                struct gm_piece *v = &s->pieces[j];
                *v = (struct gm_piece){.r = {a, p[i].cpu + (a-p[i].guest), size}};
                while (k < gm_count && gm_history[k+1].r.guest < a) k++;
                if (k < gm_count && gm_same(&gm_history[k+1].r, &v->r)) v->seen = gm_history[k+1].seen;
                // 只带着色器实际访问过的块，避免预读无关池或空洞。超过预算不能交一张假装完整的表。
                if (v->seen && gm_serial-v->seen <= 12 && s->plan_prev) {
                    while (pk <= s->plan_prev_n && s->plan_prev[pk].r.guest < a) pk++;
                    if (pk <= s->plan_prev_n && gm_same(&s->plan_prev[pk].r, &v->r) && s->plan_prev[pk].offset &&
                        s->plan_prev[pk].offset >= GM_HEADER && s->plan_prev[pk].offset + size <= limit)
                        v->offset = s->plan_prev[pk].offset;
                }
                a = pe;
            }
            end = a;
        }
        if (j < GM_ENTRIES) {
            // 热片沿用上一份片表的偏移（复用槽自己旧内容时 gm_inherit_self 才能命中，免掉整片 GPU 拷贝）；
            // 新热片填旧布局的空洞，填不下再顺序紧排。偏移稳定后同一槽反复复用不再搬数据。
            struct gm_iv { uint64_t off, end; } iv[GM_ENTRIES]; int nr = 0;
            uint64_t used = GM_HEADER;
            for (int q = 1; q <= j; q++) {
                struct gm_piece *v = &s->pieces[q];
                if (!(v->seen && gm_serial-v->seen <= 12) || !v->offset) continue;
                struct gm_iv x = {v->offset, v->offset + v->r.bytes};
                int at = nr++;
                while (at > 0 && iv[at-1].off > x.off) { iv[at] = iv[at-1]; at--; }
                iv[at] = x;
            }
            for (int q = 1; q <= j; q++) {
                struct gm_piece *v = &s->pieces[q];
                if (!(v->seen && gm_serial-v->seen <= 12) || v->offset) continue;
                uint64_t cur = GM_HEADER, size = v->r.bytes;
                for (int z = 0; z < nr; z++) {
                    if (cur + size <= iv[z].off) break;
                    if (iv[z].end > cur) cur = iv[z].end;
                }
                if (cur + size > limit) { nr = -1; break; }
                v->offset = (uint32_t)cur;
                struct gm_iv x = {cur, cur + size};
                int at = nr++;
                while (at > 0 && iv[at-1].off > x.off) { iv[at] = iv[at-1]; at--; }
                iv[at] = x;
            }
            if (nr < 0) {   // 旧布局碎片化到放不下：退回顺序紧排（行为同旧版，只是这一轮多一次 GPU 继承拷贝）
                used = GM_HEADER;
                for (int q = 1; q <= j; q++) {
                    struct gm_piece *v = &s->pieces[q];
                    if (!(v->seen && gm_serial-v->seen <= 12)) { v->offset = 0; continue; }
                    v->offset = (uint32_t)used; used += v->r.bytes;
                }
            } else {
                for (int z = 0; z < nr; z++) if (iv[z].end > used) used = iv[z].end;
            }
            if (used > limit) return 0;
            s->count = j; s->used = used;
            return 1;
        }
    }
    return 0;
}

static void gm_table(struct gm_slot *s, uint32_t *table) {
    memset(table, 0, GM_HEADER);
    table[4] = GM_TABLE;
    for (int i = 1; i < GM_ENTRIES; i++) {
        uint32_t *b = table + i * GM_WORDS;
        if (i > s->count) { b[0] = b[1] = UINT32_MAX; continue; }
        const struct gm_piece *v = &s->pieces[i];
        uint64_t start = v->r.guest, end = start + v->r.bytes;
        // 冷条目 end=start，差值字段存真实末端。热条目的差值要按无符号 64 位回绕。
        uint64_t stop = v->offset ? end : start, delta = v->offset ? v->offset - start : end;
        memcpy(b, &start, 8); memcpy(b+2, &stop, 8); memcpy(b+4, &delta, 8);
        b[7] = (uint32_t)i;   // 位号加一，0 保留给无效条目。提示为 0 强制走精确二分。
    }
    // 2 MiB 块提示（GlobalToStorage GetRawLookup；同 iOS nvn_mtl.m gmem_map）：整块落在某条目内的
    //   块号 c 在槽 (c % GM_ENTRIES) 的字 6 写 {c << 13 | 条目号}，着色器命中提示就不用做 13 步二分。
    //   槽碰撞后写覆盖前写；着色器校验块号，不符仍走二分。地址 >= 2^40 放不进 19 位块号，不写。
    for (int k = 1; k <= s->count; k++) {
        const struct gm_piece *v = &s->pieces[k];
        const uint64_t first = (v->r.guest + (1ull << 21) - 1) >> 21;
        const uint64_t last = (v->r.guest + v->r.bytes) >> 21;
        for (uint64_t c = first; c < last && c < (1ull << 19); c++) {
            const uint32_t hint = (uint32_t)((c << 13) | (unsigned)k);
            memcpy(table + (size_t)(c % GM_ENTRIES) * GM_WORDS + 6, &hint, sizeof hint);
        }
    }
}

// 只消费已完成提交的位图。旧表是不可变快照；同一地址重建池时也只能命中热度，内容总要重新同步。
// avoid：尽量不选它（上一槽，新槽要从它继承内容，原地继承做不到）；别的都不空才退回它。
// 槽全在飞时等谁：只等栅栏小于本次提交栅栏（cur = rp_sub_fence()）的槽里最小的那个——那些已交出去，等得到；
//   栅栏等于 cur 的槽被本次提交占着（本次建的表，或本次从它继承、拷贝要读它：gm_inherit 把上一槽的栅栏改成本次的，提交号却还是旧的），
//   本次没交出去之前等不得（会自锁），所以按栅栏判、不按提交号判。全被本次占着返回 0，由 gm_grow 加槽。
//   vivo 12-21：一次提交换了三回池纪元，本次三槽 + 被继承的上一槽（提交号 47615、栅栏已是本次的）占满四个，按提交号判去等它，等不到、整笔跳过
static uint64_t gm_wait_fence(uint64_t cur) {
    uint64_t f = 0;
    for (int i = 0; i < gm_nslots; i++) {
        const struct gm_slot *s = &gm_slots[i];
        if (s->fence && s->fence < cur && (!f || s->fence < f)) f = s->fence;
    }
    return f;
}
// 加一个槽（全零：没缓冲、没片表，gm_prepare 照首次建）；到 GM_SLOTS_MAX 返回 NULL，照旧具名跳过
static struct gm_slot *gm_grow(void) { return gm_nslots < GM_SLOTS_MAX ? &gm_slots[gm_nslots++] : NULL; }
static struct gm_slot *gm_take(const struct gm_slot *avoid) {
    struct gm_slot *free_slot = NULL, *done_avoid = NULL, *done_best = NULL;
    uint64_t best_fence = 0;
    for (int i = 0; i < gm_nslots; i++) {
        struct gm_slot *s = &gm_slots[i];
        const uint64_t f = s->fence;
        if (f && !rp_fence_done(f)) continue;
        if (s == avoid) done_avoid = s;
        else if (!f) { if (!free_slot) free_slot = s; }
        else if (f > best_fence) { best_fence = f; done_best = s; }
        if (!f) continue;
        const uint8_t *bits = nvn_gpu_buf_cpu(s->buf) + GM_TABLE;
        int k = 0;
        for (int j = 1; j <= s->count; j++) {
            if (!(bits[(j-1)/8] & (1u << ((j-1)%8)))) continue;
            while (k < gm_count && gm_history[k+1].r.guest < s->pieces[j].r.guest) k++;
            if (k < gm_count && gm_same(&gm_history[k+1].r, &s->pieces[j].r)) gm_history[k+1].seen = gm_serial;
        }
        s->fence = 0;
    }
    // 上一槽已经做完时优先原地复用；否则选刚刚做完、栅栏最新的那个已用槽：它上次同步离现在最近，补脏页最少。
    if (done_avoid && done_avoid->buf) return done_avoid;
    if (done_best && done_best->buf) return done_best;
    if (free_slot) return free_slot;
    return done_best ? done_best : done_avoid;
}

// 计数：每 5 秒一行。整片 = 首次 / 未布防 / 映射变；按页 = 只拷脏页与回放自写的页（并成连续段）；
// 「旧判法会整片拷」= 全局写代号或缓冲代号变了但本片没有脏页 / 自写页，旧代码会整片重拷、现在跳过的片与字节。
enum { GMW_PIECE, GMW_PAGE, GMW_BYTES, GMW_SKIP, GMW_BLIND, GMW_GONE, GMW_N };
static _Atomic uint64_t gmw[GMW_N];   // 写回：片 / 落页 / 落字节 / CPU 写过跳过的页 / 盲拷片 / 池已退役的片（完成回调 gm_writeback 累加，gms_flush 读走）
enum { GMS_CALL, GMS_EVAL, GMS_FULL, GMS_FULL_B, GMS_RUN, GMS_RUN_B, GMS_OLD, GMS_OLD_B, GMS_GPU, GMS_GPU_B,
       GMS_F_FIRST, GMS_F_UNARMED, GMS_F_MAP, GMS_F_UNREL, GMS_INH, GMS_INH_B, GMS_INH_CP,
       GMS_LOG, GMS_PAGE, GMS_REUSE, GMS_INH_SAME, GMS_INH_SAME_B, GMS_INH_MOV,
       GMS_NEWSLOT, GMS_WRITE_ARM, GMS_N };
static uint64_t gms[GMS_N], gms_at;
void gm_diag_write_arm(void) { gms[GMS_WRITE_ARM]++; }
static void gms_flush(void) {
    const uint64_t now = rp_fu_now();
    if (!gms_at) { gms_at = now; return; }
    if (now - gms_at < 5000000000ull) return;
    char b[640];
    snprintf(b, sizeof b, "池表同步 %.1f 秒：调用 %llu 次、看片 %llu 次；整片拷 %llu 次 %.1f MB，按页拷 %llu 段 %.1f MB；"
             "旧判法会整片拷、现在跳过 %llu 片 %.1f MB；GPU 在途拷 %llu 次 %.1f MB；整片原因 首次 %llu 未布防 %llu 映射变 %llu 跟踪不可靠 %llu；"
             "新槽继承 %llu 片 %.1f MB（%llu 次 GPU 拷）；日志读 %llu 次、逐页扫描 %llu 次", (double)(now - gms_at) / 1e9,
             (unsigned long long)gms[GMS_CALL], (unsigned long long)gms[GMS_EVAL], (unsigned long long)gms[GMS_FULL], (double)gms[GMS_FULL_B] / 1048576.0,
             (unsigned long long)gms[GMS_RUN], (double)gms[GMS_RUN_B] / 1048576.0, (unsigned long long)gms[GMS_OLD], (double)gms[GMS_OLD_B] / 1048576.0,
             (unsigned long long)gms[GMS_GPU], (double)gms[GMS_GPU_B] / 1048576.0,
             (unsigned long long)gms[GMS_F_FIRST], (unsigned long long)gms[GMS_F_UNARMED], (unsigned long long)gms[GMS_F_MAP], (unsigned long long)gms[GMS_F_UNREL],
             (unsigned long long)gms[GMS_INH], (double)gms[GMS_INH_B] / 1048576.0, (unsigned long long)gms[GMS_INH_CP],
             (unsigned long long)gms[GMS_LOG], (unsigned long long)gms[GMS_PAGE]);
    { size_t l = strlen(b);
      snprintf(b + l, sizeof b - l, "；原地复用 %llu 次（同偏移继承 %llu 片 %.1f MB，偏移变未继承 %llu 片）",
               (unsigned long long)gms[GMS_REUSE], (unsigned long long)gms[GMS_INH_SAME], (double)gms[GMS_INH_SAME_B] / 1048576.0,
               (unsigned long long)gms[GMS_INH_MOV]);
      snprintf(b + strlen(b), sizeof b - strlen(b), "；新槽 %llu、armed 写回 %llu",
               (unsigned long long)gms[GMS_NEWSLOT], (unsigned long long)gms[GMS_WRITE_ARM]); }
    nvn_plat_log(NVN_PLAT_LOG_INFO, "draw", b);
    uint64_t w[GMW_N]; int any = 0;
    for (int k = 0; k < GMW_N; k++) { w[k] = atomic_exchange_explicit(&gmw[k], 0, memory_order_relaxed); any |= w[k] != 0; }
    if (any) {
        snprintf(b, sizeof b, "池表写回 %.1f 秒：片 %llu、落 %llu 段 %.1f MB、CPU 同步后写过跳过 %llu 页、未布防整片比对 %llu 片、池已退役 %llu 片",
                 (double)(now - gms_at) / 1e9, (unsigned long long)w[GMW_PIECE], (unsigned long long)w[GMW_PAGE], (double)w[GMW_BYTES] / 1048576.0,
                 (unsigned long long)w[GMW_SKIP], (unsigned long long)w[GMW_BLIND], (unsigned long long)w[GMW_GONE]);
        nvn_plat_log(NVN_PLAT_LOG_INFO, "draw", b);
    }
    memset(gms, 0, sizeof gms); gms_at = now;
}

// 片 [a, a+size) 按页（ps 为 2 的幂）切，dirty(lo, n) 为真的页并成连续段写进 rlo/rhi（首尾页截到片内）。
// 返回段数；超过 max 段返回 -1（调用方退整片）。纯函数，单测 graphics/nvn/tests/gm_dirty_runs_test.py。
typedef int (*gm_dirty_fn)(uint64_t lo, uint64_t n, const void *ctx);
static int gm_dirty_runs(uint64_t a, uint64_t size, uint64_t ps, gm_dirty_fn dirty, const void *ctx, uint64_t *rlo, uint64_t *rhi, int max) {
    const uint64_t end = a + size;
    uint64_t run_lo = 0; int on = 0, nr = 0;
    for (uint64_t pg = a & ~(ps - 1); pg < end; pg += ps) {
        const uint64_t lo = pg < a ? a : pg, hi = pg + ps > end ? end : pg + ps;
        const int d = dirty(lo, hi - lo, ctx) != 0;
        if (d && !on) { run_lo = lo; on = 1; }
        if (on && (!d || hi == end)) {
            if (nr == max) return -1;
            rlo[nr] = run_lo; rhi[nr] = d ? hi : lo; nr++; on = 0;
        }
    }
    return nr;
}
struct gm_dirty_ctx { uint64_t stamp; };
static int gm_page_dirty(uint64_t lo, uint64_t n, const void *ctx) {
    const struct gm_dirty_ctx *x = ctx;
    return nvn_dirty_since((const void *)(uintptr_t)lo, (size_t)n, x->stamp);
}

// 把游戏内存 [lo, hi)（在片 v 内）安全取快照，录成对本片表内偏移的有序更新。
// nvn_gpu_buf_write 当场把源拷进暂存，不再先拷一份到 gm_scratch 再拷进暂存（原先 log_span 非空时同一段拷两遍）；
// 只有没有写跟踪范围、需要 process_vm_readv 安全读时才经 gm_scratch。
static const char *gm_copy_run(nvn_gpu_cmd c, struct gm_slot *s, const struct gm_piece *v, uint64_t lo, uint64_t hi, int *flushed) {
    const uint64_t n = hi - lo;
    const void *src = (const void *)(uintptr_t)lo;
    if (!v || !v->log_span) {
        void *tmp = gm_scratch((size_t)n);
        if (!tmp || !rp_cpu_peek(src, tmp, (size_t)n)) return "pool_map_cpu_unreadable";
        src = tmp;
    }
    if (!*flushed) { rp_pass_flush(c); *flushed = 1; }
    nvn_gpu_buf_write(c, s->buf, v->offset + (lo - v->r.cpu), src, n);
    return NULL;
}

// 脏页追加日志读面（nvn_dirty_log_read）：把一片范围内的解防事件收成连续段，最多 max 段；超过退整片（over=1）。
struct gm_log_runs { uint64_t a, end, *lo, *hi; int nr, max, over; };
static void gm_log_run_cb(void *ud, uintptr_t sa, uintptr_t sb) {
    struct gm_log_runs *x = ud;
    if (x->over) return;
    uint64_t ea = (uint64_t)sa, eb = (uint64_t)sb;
    if (eb <= x->a || ea >= x->end) return;
    if (ea < x->a) ea = x->a;
    if (eb > x->end) eb = x->end;
    if (x->nr && ea <= x->hi[x->nr - 1] && eb >= x->lo[x->nr - 1]) { if (eb > x->hi[x->nr - 1]) x->hi[x->nr - 1] = eb; return; }
    if (x->nr >= x->max) { x->over = 1; return; }
    x->lo[x->nr] = ea; x->hi[x->nr] = eb; x->nr++;
}
// 给本片起一条日志游标：之后才追加的事件才算脏；调用点：整片拷贝前（布防前）或逐页兜底前。
static void gm_log_arm(struct gm_piece *v, uint64_t a, size_t size) {
    if (!nvn_dirty_span || !nvn_dirty_log_open) { v->log_ok = 0; return; }
    if (!v->log_span) v->log_span = nvn_dirty_span((const void *)(uintptr_t)a, size);
    uint64_t id, cur;
    if (v->log_span && nvn_dirty_log_open(v->log_span, &id, &cur)) { v->log_id = id; v->log_cur = cur; v->log_ok = 1; }
    else v->log_ok = 0;
}

static uint64_t gm_last_sync_ns;
static const char *gm_sync(nvn_gpu_cmd c, struct gm_slot *s, int first) {
    const int tm = rp_tm();
    const uint64_t t0 = tm ? dt_now() : 0;
#define GMS_RET(v) do { if (tm) { const uint64_t d_ = dt_now() - t0; rp_perf_add(RP_PERF_GM_SYNC_NS, d_); gm_last_sync_ns = d_; } return (v); } while (0)
    uint64_t dirty = nvn_dirty_now(), mapping = nvn_dirty_mapping_generation();
    uint64_t gen = rp_buf_epoch(), cpu_gen = rp_cpu_write_gen;
    const uint64_t wmark = rp_write_mark();
    gms[GMS_CALL]++; gms_flush();
    rp_perf_add(RP_PERF_GMS_CALL_N, 1);
    if (!first && !s->unarmed && dirty == s->dirty && mapping == s->mapping && gen == s->buf_gen &&
        cpu_gen == s->cpu_gen && !nvn_dirty_tracking_unreliable()) { rp_perf_add(RP_PERF_GMS_FAST_N, 1); GMS_RET(NULL); }
    int unarmed = 0;
    for (int hi = 0; hi < s->nhot; hi++) {
        struct gm_piece *v = &s->pieces[s->hot[hi]];
        rp_perf_add(RP_PERF_GMS_EVAL_PIECES, 1);
        uint64_t a = v->r.cpu, size = v->r.bytes;
        { const uint64_t x0 = tm ? dt_now() : 0;
          if (!rp_pool_find(a, size, NULL, NULL)) { if (tm) rp_perf_add(RP_PERF_GMS_POOLFIND_NS, dt_now() - x0); GMS_RET("pool_map_range_retired"); }
          if (tm) rp_perf_add(RP_PERF_GMS_POOLFIND_NS, dt_now() - x0); }
        const void *src = (const void *)(uintptr_t)a;
        // 有未落地的 GPU 写时，从原镜像按命令顺序拷；否则只读这一片，不为裸读取另建整池镜像。
        if (rp_buf_gpu_pending(a, size)) {
            if (!first && !v->unarmed && gen == s->buf_gen && cpu_gen == s->cpu_gen && mapping == v->mapping &&
                !nvn_dirty_since(src, size, v->dirty)) { v->dirty = dirty; v->wmark = wmark; v->mapping = mapping; continue; }
            const uint64_t gp0 = tm ? dt_now() : 0;
            rp_perf_add(RP_PERF_GMS_GPU_N, 1);
            gms[GMS_GPU]++; gms[GMS_GPU_B] += size;
            nvn_gpu_buf buf; uint64_t off;
            rp_pass_flush(c);
            if (!rp_buf_resolve(c, a, size, &buf, &off) || (off & 3)) { if (tm) rp_perf_add(RP_PERF_GMS_PENDING_NS, dt_now() - gp0); GMS_RET("pool_map_gpu_unresolved"); }
            nvn_gpu_copy_buf(c, buf, off, s->buf, v->offset, size);
            if (tm) rp_perf_add(RP_PERF_GMS_PENDING_NS, dt_now() - gp0);
            v->unarmed = 0;   // 镜像的登记和回写会推进 rp_buf_epoch，落地后再从 CPU 取数。
        } else {
            // 游戏内存这一片只有三种来源会变：游戏写（写跟踪）、GPU 写落地（落地的 memcpy 同样触发写跟踪；未跟踪的池
            // 在下面 nvn_dirty_protect_armed 处判成未布防、每次整片取）、回放自己在 CPU 上写（rp_write_note 区间日志）。
            // 所以按页判：只拷脏页和回放自写过的页。全局代号 rp_cpu_write_gen / rp_buf_epoch 任何一处写或换帧都会变，
            // 拿它们判会让每次计算派发都把所有热片整片重拷（安卓提交线程剖面 gm_sync 占 34.65%），这里不再用。
            gms[GMS_EVAL]++;
            // 先定要拷的段，再整片重新布防，最后才读：布防之后的写一定落进下一轮的脏页（与原先「先布防后取快照」同序），
            // 读在布防前会漏掉「已解保护的脏页在读完、布防前又被写」的那一笔。段太多（> GM_RUNS）退整片。
            enum { GM_RUNS = 32 };
            uint64_t rlo[GM_RUNS], rhi[GM_RUNS]; int nr = 0;
            // 继承来的片（gm_inherit）内容是上一槽最后一次同步时的样子、戳也随之继承：按非首次判，只补脏页
            const int pf = first && !v->inherit, unrel = nvn_dirty_tracking_unreliable();
            int full = pf || v->unarmed || mapping != v->mapping || unrel;
            if (full) { gms[GMS_F_FIRST] += pf; gms[GMS_F_UNARMED] += v->unarmed != 0 && !pf; gms[GMS_F_MAP] += mapping != v->mapping && !pf; gms[GMS_F_UNREL] += unrel && !pf; }
            if (!full) {
                // 优先读脏页追加日志（每片一条游标）：只处理解防事件，不逐页查写代号（真机 1.5 MB 片每笔扫 384 页，
                // 每帧上百次同步约 100 万页查代号，占回放线程 20+ 毫秒）。日志不可用 / 环绕 / 回放自写本片时退回逐页。
                int log_done = 0;
                if (v->log_ok && nvn_dirty_log_read) {
                    rp_perf_add(RP_PERF_GMS_LOG_N, 1);
                    gms[GMS_LOG]++;
                    const uint64_t lg0 = tm ? dt_now() : 0;
                    struct gm_log_runs lx = {.a = a, .end = a + size, .lo = rlo, .hi = rhi, .max = GM_RUNS};
                    uint64_t cur = v->log_cur;
                    if (nvn_dirty_log_read(v->log_span, v->log_id, &cur, gm_log_run_cb, &lx)) {
                        v->log_cur = cur;
                        if (lx.over) { full = 1; nr = 0; }
                        else { nr = lx.nr; log_done = 1; }
                    } else {
                        v->log_ok = 0; v->log_span = NULL;   // 日志作废 / 环绕：本次退回逐页，布防前重起游标
                    }
                    if (tm) rp_perf_add(RP_PERF_GMS_LOGREAD_NS, dt_now() - lg0);
                }
                // 回放自己在 CPU 上写的页（rp_write_note）已经由 nvn_dirty_note_write 记进同一份脏页日志 / 页代号，
                // 不再靠 WL_N 写区间环兜底（环满会把整片都判成写过，真机每帧白拷 34MB / 2.76ms）。
                if (!full && !log_done) {
                    gms[GMS_PAGE]++;
                    const uint64_t ps = nvn_dirty_page_size();
                    if (ps) rp_perf_add(RP_PERF_GMS_PAGES, (uint64_t)1 + ((a & (ps - 1)) + size - 1) / ps);
                    const uint64_t sc0 = tm ? dt_now() : 0;
                    const struct gm_dirty_ctx x = {v->dirty};
                    nr = gm_dirty_runs(a, size, ps, gm_page_dirty, &x, rlo, rhi, GM_RUNS);
                    if (tm) rp_perf_add(RP_PERF_GMS_SCAN_NS, dt_now() - sc0);
                    if (nr > 0) rp_perf_add(RP_PERF_GMS_RUNS, (uint64_t)nr);
                    if (nr < 0) { full = 1; nr = 0; }
                }
                if (!full && !nr) {
                    if (cpu_gen != s->cpu_gen || gen != s->buf_gen) { gms[GMS_OLD]++; gms[GMS_OLD_B] += size; }
                    if (!v->log_ok) gm_log_arm(v, a, (size_t)size);
                    v->dirty = dirty; v->wmark = wmark; v->mapping = mapping;
                    continue;   // 本片一页没变：保护仍在，不重新布防
                }
            }
            // 整片 / 首次 / 刚退回逐页：布防前起一条日志游标（之后写入必进日志；布防前的事件会重读一次，只多拷不漏）。
            if ((full || !v->log_ok) && nvn_dirty_span && nvn_dirty_log_open) gm_log_arm(v, a, (size_t)size);
            // 只有重新保护过的页才保证后续写入推进脏页代号。未跟踪、并发解保护或缺少钩子时，
            // 下一笔仍需取新快照，不能因为没有脏页就复用这一片。布防总按整片。
            const uint64_t pr0 = tm ? dt_now() : 0;
            v->unarmed = !nvn_dirty_protect_armed || !nvn_dirty_protect_armed(src, (size_t)size);
            if (tm) rp_perf_add(RP_PERF_GMS_PROTECT_NS, dt_now() - pr0);
            unarmed |= v->unarmed;
            if (pf) {
                gms[GMS_FULL]++; gms[GMS_FULL_B] += size;
                rp_perf_add(RP_PERF_GMS_FULL_N, 1);
                const uint64_t sn0 = tm ? dt_now() : 0;
                if (!(v->log_span ? (memcpy(nvn_gpu_buf_cpu(s->buf)+v->offset, src, (size_t)size), 1) : rp_cpu_peek(src, nvn_gpu_buf_cpu(s->buf)+v->offset, size))) { if (tm) rp_perf_add(RP_PERF_GMS_SNAP_NS, dt_now() - sn0); GMS_RET("pool_map_cpu_unreadable"); }
                if (tm) rp_perf_add(RP_PERF_GMS_SNAP_NS, dt_now() - sn0);
                v->dirty = dirty; v->wmark = wmark; v->mapping = mapping;
                continue;
            }
            // 同一提交内已经有命令在读它，不能再直写。先安全取快照，再录有序更新。
            int flushed = 0;
            if (full) { rlo[0] = a; rhi[0] = a + size; nr = 1; gms[GMS_FULL]++; gms[GMS_FULL_B] += size; rp_perf_add(RP_PERF_GMS_FULL_N, 1); }
            else for (int k = 0; k < nr; k++) { gms[GMS_RUN]++; gms[GMS_RUN_B] += rhi[k] - rlo[k]; }
            for (int k = 0; k < nr; k++) {
                const uint64_t cp0 = tm ? dt_now() : 0;
                const char *why = NULL;
                if (first) {
                    // 新槽在本次提交里还没交给任何绘制 / 派发读过（gm_current 还没换到它），直接写宿主映射即可；
                    // 原先按有序 GPU 更新录一段再在注入前结束通道，一帧多出几十笔拷贝与切遍。
                    const size_t n = (size_t)(rhi[k] - rlo[k]);
                    uint8_t *dst = nvn_gpu_buf_cpu(s->buf) + v->offset + (rlo[k] - a);
                    const void *srcp = (const void *)(uintptr_t)rlo[k];
                    if (!(v->log_span ? (memcpy(dst, srcp, n), 1) : rp_cpu_peek(srcp, dst, n))) why = "pool_map_cpu_unreadable";
                } else why = gm_copy_run(c, s, v, rlo[k], rhi[k], &flushed);
                if (tm) rp_perf_add(RP_PERF_GMS_COPY_NS, dt_now() - cp0);
                if (why) GMS_RET(why);
            }
        }
        v->dirty = dirty; v->wmark = wmark; v->mapping = mapping;
    }
    s->unarmed = unarmed; s->dirty = dirty; s->mapping = mapping; s->buf_gen = gen; s->cpu_gen = cpu_gen; s->wmark = wmark;
    GMS_RET(NULL);
#undef GMS_RET
}

// 新槽从上一槽继承：两槽里范围相同（guest / cpu / 字节都同）的热片，用 GPU 从上一槽拷到新槽，
// 新槽的戳（脏页 / 写入记号 / 映射 / 代号）取上一槽最后一次同步时的值，首次同步对这些片只补脏页。
// 每换一次提交就把所有热片整片从游戏内存重取一遍，是池表同步剩下的大头。
// 片按地址顺序紧挨着排（gm_plan），两边都连续的继承片并成一次拷贝，少打屏障。片 16 字节对齐，满足 copy_buf 的 4 字节要求。
// 上一槽的栅栏延到本次提交：拷贝在本次提交里，GPU 读完前 gm_take 不能把上一槽拿去 CPU 改写。
// inplace：s == prev 且缓冲没重建，直接用 gm_history 里的旧片表（gm_plan 已覆盖 s->pieces），同偏移的片原样沿用、不拷。
// 复用槽自己的旧内容：换提交时被 gm_take 选中的已做完槽不一定就是上一槽，但它的缓冲内容仍在（上次同步/回写已完成），
// 同范围且同偏移的热片不用从上一槽拷，只要沿用自己上次的脏页游标/栅栏，gm_sync 只补这期间的脏页。
static int gm_inherit_self(struct gm_slot *s, const struct gm_piece *pp, int pn) {
    if (!pp || pn <= 0 || !s || !s->pieces) return 0;
    int n = 0, k = 1;
    for (int j = 1; j <= s->count; j++) {
        struct gm_piece *v = &s->pieces[j];
        if (!v->offset) continue;
        while (k <= pn && pp[k].r.guest < v->r.guest) k++;
        if (k > pn) break;
        const struct gm_piece *pv = &pp[k];
        if (!pv->offset || !gm_same(&pv->r, &v->r) || pv->offset != v->offset) continue;
        v->inherit = 1; v->unarmed = pv->unarmed;
        v->log_ok = pv->log_ok; v->log_id = pv->log_id; v->log_cur = pv->log_cur; v->log_span = pv->log_span;
        v->dirty = pv->dirty; v->wmark = pv->wmark; v->mapping = pv->mapping;
        n++;
        gms[GMS_INH]++; gms[GMS_INH_B] += v->r.bytes;
        gms[GMS_INH_SAME]++; gms[GMS_INH_SAME_B] += v->r.bytes;
    }
    return n;
}

static int gm_inherit(nvn_gpu_cmd c, struct gm_slot *s, struct gm_slot *prev, int inplace) {
    if (!prev || !prev->buf || !prev->pieces || !prev->count) return 0;
    if (prev == s && !inplace) return 0;
    const struct gm_piece *pp = inplace ? gm_history : prev->pieces;
    const int pn = inplace ? gm_count : prev->count;
    int n = 0, k = 1, flushed = 0;
    uint64_t rs = 0, rd = 0, rl = 0;
    for (int j = 1; j <= s->count; j++) {
        struct gm_piece *v = &s->pieces[j];
        if (!v->offset || v->inherit) continue;
        while (k <= pn && pp[k].r.guest < v->r.guest) k++;
        if (k > pn) break;
        const struct gm_piece *pv = &pp[k];
        if (!pv->offset || !gm_same(&pv->r, &v->r)) continue;
        if (inplace) {
            if (pv->offset != v->offset) { gms[GMS_INH_MOV]++; continue; }
            v->inherit = 1; v->unarmed = pv->unarmed;
            v->log_ok = pv->log_ok; v->log_id = pv->log_id; v->log_cur = pv->log_cur; v->log_span = pv->log_span;
            v->dirty = pv->dirty; v->wmark = pv->wmark; v->mapping = pv->mapping;
            n++; gms[GMS_INH_SAME]++; gms[GMS_INH_SAME_B] += v->r.bytes; gms[GMS_INH]++; gms[GMS_INH_B] += v->r.bytes;
            continue;
        }
        v->inherit = 1; v->unarmed = pv->unarmed;
        v->log_ok = pv->log_ok; v->log_id = pv->log_id; v->log_cur = pv->log_cur; v->log_span = pv->log_span;
        v->dirty = pv->dirty; v->wmark = pv->wmark; v->mapping = pv->mapping;
        n++;
        gms[GMS_INH]++; gms[GMS_INH_B] += v->r.bytes;
        if (rl && rs + rl == pv->offset && rd + rl == v->offset) { rl += v->r.bytes; continue; }
        if (rl) { if (!flushed) { rp_pass_flush(c); flushed = 1; } nvn_gpu_copy_buf(c, prev->buf, rs, s->buf, rd, rl); gms[GMS_INH_CP]++; }
        rs = pv->offset; rd = v->offset; rl = v->r.bytes;
    }
    if (rl) { if (!flushed) { rp_pass_flush(c); flushed = 1; } nvn_gpu_copy_buf(c, prev->buf, rs, s->buf, rd, rl); gms[GMS_INH_CP]++; }
    if (n) {
        s->dirty = prev->dirty; s->wmark = prev->wmark; s->mapping = prev->mapping; s->buf_gen = prev->buf_gen; s->cpu_gen = prev->cpu_gen;
        prev->fence = s->fence;
    }
    return n;
}


// 本次提交做完（完成回调线程，栅栏发布之前：gm_take 要等栅栏，回调跑完之前本槽不会被改写）后，按写日志位把 GPU 写过的池片写回游戏内存。
// 写日志是池表 SSBO 里访问位图后的一段位图（绑定偏移 1），每位对应一个片号，由着色器的 Store / 原子置位。
// 写回的目的地是片的宿主地址 r.cpu（同 gm_sync 读的那一处）；r.guest 是 GPU 地址，只用于着色器查表。
// 位只说「这一片 GPU 写过」，不说写了哪几个字节，一片可以有几十 MB。所以按页落：
//   - 同步之后 CPU 没写过的页（脏页戳 s->dirty 之后没脏）：游戏内存这页仍是上传时的内容，和镜像不同的字节只能是 GPU 写的，
//     先比再拷，相同的页不拷（拷了会把整页标脏、下一次同步白传一遍）；
//   - 同步之后 CPU 写过的页：分不出哪些字节是谁写的，整页拷会把游戏刚写的数据倒回旧值。跳过不落，计数并具名打前几条；
//   - 片未布防 / 跟踪不可靠：脏页戳不可信，只能整片比对后拷（计数为盲拷）。
// 读写游戏内存都经 rp_rw 别名：完成回调里同页可能还有别的回写没落地（sub_release 已开 rp_rw_scope）。
int nvn_gpu_buf_invalidate_cpu(nvn_gpu_buf b, uint64_t offset, uint64_t bytes) __attribute__((weak));
static void gm_wb_span(const uint8_t *src, uint64_t lo, uint64_t n) {
    const void *g = rp_rw_ptr((void *)(uintptr_t)lo, (size_t)n);
    if (!memcmp(g, src, (size_t)n)) return;
    rp_rw_copy((void *)(uintptr_t)lo, src, (size_t)n);
    atomic_fetch_add_explicit(&gmw[GMW_PAGE], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&gmw[GMW_BYTES], n, memory_order_relaxed);
}
static void gm_writeback(void *arg, int ok) {
    struct gm_slot *s = (struct gm_slot *)arg;
    if (!ok || !s || !s->buf || !s->pieces) return;
    if (nvn_gpu_buf_invalidate_cpu && !nvn_gpu_buf_invalidate_cpu(s->buf, 0, s->used)) return;
    const uint8_t *cpu = nvn_gpu_buf_cpu(s->buf);
    if (!cpu) return;
    const uint64_t ps = nvn_dirty_page_size();
    const int unrel = nvn_dirty_tracking_unreliable();
    for (int i = 1; i <= s->count; i++) {
        if (!(cpu[GM_LOG + (i >> 3)] & (1u << (i & 7)))) continue;
        const struct gm_piece *v = &s->pieces[i];
        if (!v->offset || !v->r.bytes || v->r.bytes > GM_PIECE_MAX) continue;
        const uint64_t a = v->r.cpu, end = a + v->r.bytes;
        if (!rp_pool_find(a, v->r.bytes, NULL, NULL)) {   // 池在提交期间退役：不写已还给系统的地址
            atomic_fetch_add_explicit(&gmw[GMW_GONE], 1, memory_order_relaxed);
            continue;
        }
        atomic_fetch_add_explicit(&gmw[GMW_PIECE], 1, memory_order_relaxed);
        const uint8_t *src = cpu + v->offset;
        const int blind = v->unarmed || unrel || !ps || (ps & (ps - 1));
        if (blind) atomic_fetch_add_explicit(&gmw[GMW_BLIND], 1, memory_order_relaxed);
        for (uint64_t lo = a; lo < end;) {
            uint64_t hi = blind ? end : (lo & ~(ps - 1)) + ps;
            if (hi > end) hi = end;
            if (!blind && nvn_dirty_since((const void *)(uintptr_t)lo, (size_t)(hi - lo), s->dirty)) {
                const uint64_t k = atomic_fetch_add_explicit(&gmw[GMW_SKIP], 1, memory_order_relaxed);
                if (k < 8) {
                    char b[240];
                    snprintf(b, sizeof b, "池表写回跳过一页：片 %d（GPU 地址 0x%llx）宿主页 0x%llx 长 %llu 在同步之后被 CPU 写过，"
                             "这页上 GPU 的写不落（整页拷会把 CPU 刚写的数据倒回旧值）", i,
                             (unsigned long long)(v->r.guest + (lo - a)), (unsigned long long)lo, (unsigned long long)(hi - lo));
                    nvn_plat_log(NVN_PLAT_LOG_INFO, "draw", b);
                }
            } else gm_wb_span(src + (lo - a), lo, hi - lo);
            lo = hi;
        }
    }
}

static const char *gm_arm_writeback(struct gm_slot *s, uint64_t sub) {
    if (!s || s->wb_sub == sub) return NULL;
    { extern void gm_diag_write_arm(void); gm_diag_write_arm(); }
    if (!rp_sub_defer(gm_writeback, s)) return "pool_map_writeback_register";
    s->wb_sub = sub;
    return NULL;
}

static const char *gm_prepare(nvn_gpu_cmd c, unsigned st, int writes) {
    const int tm = rp_tm();
    const uint64_t t0 = tm ? dt_now() : 0;
    rp_perf_add(RP_PERF_GM_PREP_N, 1);
    const nvn_gpu_caps *caps = caps_cached();
    if (!(caps->storage_stages & (1u << st))) return "pool_map_stage_atomics_unsupported";
    // 回放核心的部分夹具只链绘制模块。没有提交完成、脏页或池快照钩子时，不能使用裸池表。
    if (!rp_pool_mirror_epoch || !rp_pool_ranges || !rp_sub_fence || !rp_fence_done || !nvn_dirty_since)
        return "pool_map_optional_hooks_missing";
    uint64_t sub = rp_sub_serial(), epoch = rp_pool_mirror_epoch(NULL, 0);
    if (gm_current && gm_current->sub == sub && gm_current->epoch == epoch) {
        rp_perf_add(RP_PERF_GM_FAST_N, 1);
        const char *why = gm_sync(c, gm_current, 0);
        if (why) return why;
        if (writes) why = gm_arm_writeback(gm_current, sub);
        if (tm) rp_perf_add(RP_PERF_GM_PREP_NS, dt_now() - t0);
        return why;
    }

    struct gm_slot *const prev = gm_current;
    gm_current = NULL;
    gm_serial++;
    const uint64_t tk0 = tm ? dt_now() : 0;
    struct gm_slot *s = gm_take(prev);
    if (!s) {   // 没有空槽：等最早一个已交出的槽做完再取，不整笔跳过（原先这里直接 pool_map_in_flight，一局跳过 25–162 笔）
        const uint64_t f = gm_wait_fence(rp_sub_fence());
        if (f && nvn_gpu_ok(nvn_gpu_fence_wait(f, 5000000000ull, NULL))) s = gm_take(prev);
    }
    if (!s) s = gm_grow();   // 全被本次提交占着：加槽
    if (!s) return "pool_map_in_flight";
    if (tm) rp_perf_add(RP_PERF_GM_TAKE_NS, dt_now() - tk0);
    rp_perf_add(RP_PERF_GM_NEW_N, 1);
    gms[GMS_NEWSLOT]++;
    const nvn_gpu_buf old_buf = s->buf;
    const int old_count = s->count;
    const uint64_t al0 = tm ? dt_now() : 0;
    if (!s->pieces) s->pieces = calloc(GM_ENTRIES, sizeof *s->pieces);
    if (!gm_history) gm_history = calloc(GM_ENTRIES, sizeof *gm_history);
    if (!gm_self) gm_self = calloc(GM_ENTRIES, sizeof *gm_self);
    if (!gm_ranges) gm_ranges = malloc(GM_ENTRIES * sizeof *gm_ranges);
    struct rp_pool_range *const ranges = gm_ranges;
    if (!ranges || !s->pieces || !gm_history || !gm_self) return "pool_map_alloc";
    int self_n = 0;
    if (old_buf && old_count > 0 && old_count < GM_ENTRIES) {
        memcpy(gm_self + 1, s->pieces + 1, (size_t)old_count * sizeof *gm_self);
        self_n = old_count;
    }
    if (tm) rp_perf_add(RP_PERF_GM_ALLOC_NS, dt_now() - al0);
    const uint64_t rg0 = tm ? dt_now() : 0;
    int n = rp_pool_ranges(ranges, GM_ENTRIES-1, &s->epoch);
    if (tm) rp_perf_add(RP_PERF_GM_RANGES_NS, dt_now() - rg0);
    const uint64_t pl0 = tm ? dt_now() : 0;
    s->plan_prev = self_n > 0 ? gm_self : (gm_history && gm_count > 0 ? gm_history : NULL);
    s->plan_prev_n = self_n > 0 ? self_n : gm_count;
    int ok = n >= 0 && gm_plan(s, ranges, n, gm_budget(caps));
    if (tm) rp_perf_add(RP_PERF_GM_PLAN_NS, dt_now() - pl0);
    if (!ok) return n < 0 ? "pool_map_snapshot" : "pool_map_size_or_alignment";
    if (!s->hot) s->hot = calloc(GM_ENTRIES, sizeof *s->hot);
    if (!s->hot) return "pool_map_alloc";
    { uint32_t np = s->count, nh = 0;
      for (int k = 1; k <= s->count; k++) if (s->pieces[k].offset) s->hot[nh++] = (uint16_t)k;
      s->nhot = (int)nh;
      rp_perf_add(RP_PERF_GM_PIECES, np); rp_perf_add(RP_PERF_GM_HOT, nh); }
    const uint64_t bf0 = tm ? dt_now() : 0;
    if (s->capacity < s->used) {
        if (s->buf) nvn_gpu_buf_release(s->buf, NULL, NULL);
        s->buf = NULL; s->capacity = 0;
        nvn_gpu_err err = {0};
        if (!nvn_gpu_ok(nvn_gpu_buf_create(s->used, NVN_GPU_MEM_SHARED, NULL, &s->buf, &err))) return "pool_map_gpu_alloc";
        s->capacity = s->used;
    }
    uint8_t *cpu = nvn_gpu_buf_cpu(s->buf);
    if (!cpu) return "pool_map_not_shared";
    if (tm) rp_perf_add(RP_PERF_GM_ALLOC_NS, dt_now() - bf0);
    const uint64_t tb0 = tm ? dt_now() : 0;
    gm_table(s, (uint32_t *)cpu);
    if (tm) rp_perf_add(RP_PERF_GM_TABLE_NS, dt_now() - tb0);
    // 即使中途失败，之前已录的有序拷贝也可能引用本缓冲，必须等它们的栅栏。
    s->sub = sub; s->fence = rp_sub_fence();
    const uint64_t ti0 = tm ? dt_now() : 0;
    int self_used = 0;
    if (old_buf && s->buf == old_buf && self_n > 0) self_used = gm_inherit_self(s, gm_self, self_n) > 0;
    if (self_used) gms[GMS_REUSE]++;
    if (prev && prev != s) gm_inherit(c, s, prev, 0);
    else if (s == prev && old_buf != NULL && s->buf == old_buf) gm_inherit(c, s, prev, 1);
    const char *why = gm_sync(c, s, 1);
    if (tm) { const uint64_t n_ = dt_now(), d_ = n_ - ti0; rp_perf_add(RP_PERF_GM_INHERIT_NS, d_ > gm_last_sync_ns ? d_ - gm_last_sync_ns : 0); }
    if (why) return why;
    if (s->epoch != rp_pool_mirror_epoch(NULL, 0)) return "pool_map_range_retired";
    memcpy(gm_history+1, s->pieces+1, (size_t)s->count * sizeof *s->pieces);
    if (writes) {
        const char *why = gm_arm_writeback(s, sub);
        if (why) return why;
    }
    gm_count = s->count; gm_current = s;
    if (tm) rp_perf_add(RP_PERF_GM_PREP_NS, dt_now() - t0);
    return NULL;
}
