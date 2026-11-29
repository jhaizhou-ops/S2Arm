// 回放主循环与提交（对齐 nvn_mtl.m：nvn_be_exec @14491、nvn_be_sub_begin @1171、nvn_be_sub_commit @2210、nvn_xqueue.inc xq_piece @106）。
// 一次游戏提交 = 一段后端命令 = 一个栅栏值；绘制攒在段里，不逐笔提交，CPU 不等完成。
// 「GPU 完成后才可见」的 CPU 副作用（事件值、计数器）挂在本段的完成回调里做。
#include "rp_exec.h"
#include "rp_state.h"
#include "nvn_unimpl.h"
#include "nvn_plat.h"
#include "nvn_backend.h"
#include "nvn_mtl.h"   // 上沿声明（nvn_be_* 与 NVN_EV_WAIT；文件名是历史名，内容与 Metal 无关）
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

void nvn_hle_queue_enter(void *q);   // hle_nvn.c
void nvn_hle_piece_begun(void);
int s2a_guest_tick_from_host_ns(uint64_t host_ns, uint64_t *out);
uint64_t s2a_guest_tick(void);       // 运行时：游戏的系统计数器（与游戏自己读到的同一个钟）

#define OPN(x) [x] = #x
static const char *const k_op_name[OP_NVN2_END_] = {
    OPN(OP_END), OPN(OP_JUMP), OPN(OP_BEGIN), OPN(OP_CALL), OPN(OP_SIGNAL_EVENT), OPN(OP_REPORT_COUNTER), OPN(OP_COPY_B2B), OPN(OP_UPDATE_UB),
    OPN(OP_SET_RT), OPN(OP_CLEAR_COLOR), OPN(OP_CLEAR_DS), OPN(OP_VIEWPORTS), OPN(OP_SCISSOR), OPN(OP_DEPTH_RANGE),
    OPN(OP_BIND_PROGRAM), OPN(OP_BIND_STATE), OPN(OP_BIND_VATTR), OPN(OP_BIND_VSTREAM), OPN(OP_BIND_VBUF),
    OPN(OP_BIND_UBO), OPN(OP_BIND_SSBO), OPN(OP_BIND_TEX), OPN(OP_BIND_SAMP),
    OPN(OP_STENCIL), OPN(OP_POLY_OFFSET), OPN(OP_DRAW), OPN(OP_DRAW_IDX), OPN(OP_DISPATCH), OPN(OP_BARRIER),
    OPN(OP_SET_TEX_POOL), OPN(OP_SET_SAMP_POOL), OPN(OP_COPY_B2T), OPN(OP_BLEND_COLOR), OPN(OP_COPY_T2B), OPN(OP_BIND_IMG), OPN(OP_COPY_T2T),
    OPN(OP_RESET_COUNTER), OPN(OP_CLEAR_TEX), OPN(OP_CLEAR_BUF), OPN(OP_DEPTH_CLAMP), OPN(OP_RENDER_COND), OPN(OP_FENCE_SYNC),
    OPN(OP_TF_BIND), OPN(OP_TF_STATE), OPN(OP_RAST_DISCARD), OPN(OP_VP_SWIZZLE), OPN(OP_BIND_TEX1), OPN(OP_PRIM_RESTART), OPN(OP_SET_PATCH_SIZE),
    OPN(OP_DRAW_TEX), OPN(OP_WAIT_SYNC), OPN(OP_ALPHA_REF),
    OPN(OP_PUSH_CONST), OPN(OP_DLSS), OPN(OP_PUSH_CONST_PTR), OPN(OP_MULTI_DRAW),
};
#undef OPN
// 加了新命令这里就红：名字表、接线表（docs/直连_Vulkan回放接线表.tsv）、nvn_be_exec 三处同批补。
_Static_assert(OP_COUNT_ == 52 && OP_NVN2_END_ == 56, "录制命令个数变了：补 k_op_name、接线表和 nvn_be_exec");
const char *rp_op_name(uint32_t op) { return op < OP_NVN2_END_ && k_op_name[op] ? k_op_name[op] : "OP_?"; }

// ---------- 提交 ----------
// 固定地址的段属结果：mid 回调不能碰仍会 realloc 的 post 表。最后一段回调后统一回收。
struct ts_segment { struct ts_segment *next; uint32_t count; nvn_gpu_timestamp_result values[NVN_GPU_TIMESTAMP_SLOTS]; };
struct post { volatile uint32_t *val; uint32_t mode, v; uint64_t report; uint32_t type; struct ts_segment *ts; uint32_t slot; };   // 完成后写事件值（mode 0 写 / 1 加）；report 非 0 = 计数器报告的写回地址
struct occ_ev { uint32_t pos; uint32_t report; uint64_t addr; };   // 遮挡计数的事件：发生时本段已经开过 pos 个槽；report 0 = 复位、1 = 报告（写回 addr）
struct gw_ev { uint64_t pool_key, id; };   // 本段里 GPU 写进池的一段（rp_buf_gpu_write_note 的登记）
struct sub { struct ts_segment *ts_head, *ts_current; uint32_t refs; /* 录制者/末段回调持一引用，每个 mid 回调另持一引用。 */
             struct post *p; int n, cap, nfx; /* nfx：p 里时间戳报告以外的条数 */ uint64_t t_commit; struct occ_ev *oe; int noe, oecap; uint64_t fence; struct gw_ev *gw; int ngw, gwcap;
    uint64_t *oc; uint32_t noc, occ_base; };   // oc：中途交过段的提交，各段的遮挡槽结果按整次提交的槽号攒在这里（没拆过为 NULL）；occ_base：最后一段的第一个槽号
// 分时读数（上屏那边每 5 秒取走一次清零）：一次队列提交里回放花的、交给后端花的、游戏等围栏花的、段从提交到完成隔了多久
// 回放层只从这里取时刻。宿主单测（android/tests/replay_exec_time_test.c）把本文件整个编进测试 TU 时先定义
// S2A_RP_EXEC_TEST_CLOCK，换成测试可控的虚拟钟（否则「一帧回放花了多久」没有手算得出的期望值）；
// 生产构建不带这个宏，走的就是下面那行 CLOCK_MONOTONIC，行为与开销都不变。
#ifdef S2A_RP_EXEC_TEST_CLOCK
uint64_t s2a_rp_test_clock_ns(void);   // 测试提供
static uint64_t now_ns(void) { return s2a_rp_test_clock_ns(); }
#else
static uint64_t now_ns(void) { struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec; }
#endif
static uint64_t g_pf[RP_PERF_N];
void rp_perf_take(uint64_t out[RP_PERF_N]) { for (int i = 0; i < RP_PERF_N; i++) out[i] = __atomic_exchange_n(&g_pf[i], 0, __ATOMIC_ACQ_REL); }
static void pf_add(int i, uint64_t v) { __atomic_fetch_add(&g_pf[i], v, __ATOMIC_RELAXED); }

// ---------- 逐帧分项账（长帧归因，开关 nvk_hitch_log） ----------
// 5 秒窗口的 g_pf 混了多帧，回答不了「这一帧的 227 毫秒花在哪」。这里另起一组只在帧边界由 [上屏] 取走的计数器，
// 累计点就是 rp_perf_add 的同一批（见 fr_slot_of：取程序 / 开通道 / 取管线 / 绑定 / 后端绘制 / 收尾）。
// 只投影「每笔绘制的每一步已经各记一次」的那几项，不在 OP_CALL 递归 / 通道 / 收尾这些嵌套层再做汇总——
// 子步骤的时间已经记在各自的项里，再汇总一次就是重复统计（与 W1 帧级回放耗时同一条规矩）。
// 开关是 nvk_hitch_log（与长帧行同一个值，进程内缓存一次）：关着时每次 rp_perf_add 只多一次缓存判断，
// 不取时刻、不分配、不写。
static uint64_t g_fr_perf[RP_FR_N];
static int g_fr_perf_state = -1;   // -1 = 开关还没读；0 = 关；1 = 开
static int fr_perf_on(void) {
    if (g_fr_perf_state < 0) g_fr_perf_state = nvn_plat_flag("nvk_hitch_log", 0) != 0;
    return g_fr_perf_state;
}
int rp_fr_perf_on(void) { return fr_perf_on(); }
void rp_fr_perf_take(uint64_t out[RP_FR_N]) {
    for (int i = 0; i < RP_FR_N; i++) out[i] = __atomic_exchange_n(&g_fr_perf[i], 0, __ATOMIC_RELAXED);
}
// RP_PERF_* → 帧级分项：只挑长帧行要的几项；返回 -1 = 这一项不进逐帧账。
static int fr_slot_of(int i) {
    switch (i) {
        case RP_PERF_D_PROG: return RP_FR_PROG;   // 取程序
        case RP_PERF_D_PASS: return RP_FR_PASS;   // 开通道
        case RP_PERF_D_PIPE: return RP_FR_PIPE;   // 取管线（后端取与设 / 管线缓存写盘嵌套在里面）
        case RP_PERF_D_PGET: return RP_FR_PGET;   //   其中后端取管线 + 设管线：只细分显示，不进合计
        case RP_PERF_D_BIND: return RP_FR_BIND;   // 绑定
        case RP_PERF_D_DRAW: return RP_FR_DRAW;   // 后端绘制
        case RP_PERF_D_TAIL: return RP_FR_TAIL;   // 收尾
        default: return -1;
    }
}
// 逐帧分项的唯一投影点：rp_perf_add 的累计点本来就是「每笔绘制的每一步各记一次」，
// 这里不取时刻、不做任何汇总，只把同一个数抄进帧级槽；
// 嵌套层（OP_CALL / 通道 / 收尾）不在这里重算——子步骤已经各记一次，再汇总就是重复统计。
static void fr_perf_project(int i, uint64_t v) {
    if (!fr_perf_on()) return;   // 开关关着：一次缓存判断，之后什么也不做
    int k = fr_slot_of(i);
    if (k >= 0) __atomic_fetch_add(&g_fr_perf[k], v, __ATOMIC_RELAXED);
}
void rp_perf_add(int i, uint64_t v) { pf_add(i, v); fr_perf_project(i, v); }   // 5 秒窗口 + 帧级分项（后者只在 nvk_hitch_log 打开时记）
// GPU 忙时估算：每段完成时按完成顺序累计「显卡真正在跑」的区间（判 GPU 到底忙多久、是不是墙）。
// busy += done_i - max(commit_i, done_{i-1})（第一段：done_0 - commit_0）。commit 在提交前取，done 在完成回调里取；
// 完成回调线程与提交线程都碰 g_busy_last_done，用一把锁串起来（每段一次，量级可忽略）。
static pthread_mutex_t g_busy_mu = PTHREAD_MUTEX_INITIALIZER;
static uint64_t g_busy_last_done;   // 上一段的完成时刻（按完成顺序；只在 g_busy_mu 里动）
static void busy_done(uint64_t commit, uint64_t done) {
    if (!commit || done <= commit) return;   // 没记到提交时刻 / 时钟异常：这一段不计
    pthread_mutex_lock(&g_busy_mu);
    uint64_t start = commit > g_busy_last_done ? commit : g_busy_last_done, busy = done > start ? done - start : 0;
    if (done > g_busy_last_done) g_busy_last_done = done;
    pthread_mutex_unlock(&g_busy_mu);
    if (busy) pf_add(RP_PERF_GPU_BUSY_NS, busy);
}
// 前置段的提交时刻：提交前分配，由完成回调 pre_done 带上、在回调里释放（失败段也恰好回调一次，见 nvn_backend.h 的提交契约）。
struct pre_note { uint64_t t_commit; };
static struct pre_note *pre_note_make(void) { struct pre_note *p = malloc(sizeof *p); if (p) p->t_commit = now_ns(); return p; }
static uint64_t g_done_fence;  // 已完成的最大围栏值（完成回调写，提交线程读）
static uint64_t g_occ_acc;     // 遮挡计数：自上次复位以来已完成的各槽之和（只在完成回调里动）
int s2a_nvn_render_cond(void);  // 宿主：这一款的条件渲染开没开（每款参数 render_cond）
static struct sub *g_sub;      // 当前段挂着的完成后副作用
static nvn_gpu_cmd g_cmd;      // 当前段（NULL = 后端没给出段：本次提交只走状态，不编码）
static nvn_gpu_cmd g_pre;      // 前置段：本次提交里资源同步用的传输（池镜像、贴图上传），先于 g_cmd 提交。用到才开
static uint64_t g_sub_serial;  // 第几次提交（资源按它判断「本次提交里已经用过」）
uint64_t rp_sub_serial(void) { return g_sub_serial; }
static uint64_t g_seg_serial;  // 第几个后端段（一次提交中途交过段就不止一个）。段里的暂存内容随段回收，按它判能不能复用
uint64_t rp_seg_serial(void) { return g_seg_serial; }
static uint64_t g_fence;       // 最近一次提交的栅栏值
static uint64_t g_wait_effect_fence;   // SyncWait：包括时间戳在内，所有完成回调对游戏内存的写。
static uint64_t g_effect_fence, g_finish_prev;   // 见 nvn_be_finish_publish
enum { SUB_STEP = 64 };       // 一次提交在时间线上占 64 个值：最后一段（带回写）取 g_fence + 64，它前面的前置段 / 中途先交的段依次取 +1、+2…
static uint32_t g_mid;         // 这次提交已经用掉几个中间值
static uint64_t g_split_base;  // 上次中途交段时的累计绘制笔数
static int g_ret_n;            // OP_CALL 嵌套深度
static const uint8_t *g_ret_stk[16];   // 各层 OP_CALL 之后的续点（跨队列停靠的环判用）
int nvn_cmd_call_resolve(uint64_t h, uint64_t *to);   // hle_nvn.c：CALL 目标解析（0 照执行，2 跳到同设备地址的新录制，1 隔离中，-1 块已复用）

static void red(const char *fmt, const char *why) { char b[256]; snprintf(b, sizeof b, fmt, why); nvn_plat_log(NVN_PLAT_LOG_RED, "replay", b); }
static void pre_done(void *user, const nvn_gpu_done *d) {
    struct pre_note *p = user;
    if (d->status == NVN_GPU_DONE_FAILED) red("前置段失败：%s", d->why ? d->why : "?");
    else if (p) busy_done(p->t_commit, now_ns());
    free(p);
}

// 资源同步该录进哪一段。传输不能出现在渲染通道里，所以同步一律录进前置段，它在 GPU 上先于本次提交的全部通道执行。
// 前提是「同步的内容对本次提交里每个使用点都成立」：回放发生在游戏提交之后，游戏对池内存的写在提交前已经做完，这个前提成立；
// 例外是同一资源在本次提交里已经同步过又变了（命令流里按序的写、别的线程正在写下一帧）：那一次必须排在已录的绘制之后，
// 于是结束当前通道、录进主段（通道在下一笔绘制时重开）。last_sub：该资源上次同步所在的提交序号，由调用方持有。
nvn_gpu_cmd rp_xfer_cmd(uint64_t *last_sub) {
    if (!g_cmd) return NULL;
    if (*last_sub == g_sub_serial) { if (rp_pass_is_open()) pf_add(RP_PERF_P_CUT_XFER, 1); rp_pass_end(g_cmd); return g_cmd; }
    *last_sub = g_sub_serial;
    if (!g_pre) { nvn_gpu_err err = {0}; nvn_gpu_cmd_desc d = {0, "nvn submit pre"};
        if (!nvn_gpu_ok(nvn_gpu_cmd_begin(&d, &g_pre, &err))) { g_pre = NULL; rp_pass_end(g_cmd); return g_cmd; } }
    return g_pre;
}

static uint64_t g_ts_fallbacks;
uint64_t rp_timestamp_fallback_take(void) { return __atomic_exchange_n(&g_ts_fallbacks, 0, __ATOMIC_RELAXED); }
static void ts_capture(struct ts_segment *t, const nvn_gpu_done *d) {
    if (!t || d->status == NVN_GPU_DONE_FAILED || !d->timestamps) return;
    for (uint32_t i = 0; i < t->count && i < d->ntimestamps; i++) t->values[i] = d->timestamps[i];
}
static void ts_free(struct sub *s) { struct ts_segment *t = s->ts_head;
    while (t) { struct ts_segment *next = t->next; free(t); t = next; }
}

static void sub_release(struct sub *s);
static void evq_landed(volatile uint32_t *val);   // GPU 等事件段：完成回调落地了一笔 GPU 侧事件写
static void sub_done(void *user, const nvn_gpu_done *d) {
    struct sub *s = user;
    ts_capture(s->ts_current, d);
    uint64_t t_done = now_ns();
    if (s->t_commit) { pf_add(RP_PERF_DONE_NS, t_done - s->t_commit); pf_add(RP_PERF_DONE_N, 1); }
    if (d->status != NVN_GPU_DONE_FAILED) busy_done(s->t_commit, t_done);   // 失败段没执行：不算显卡忙
    // 先落 GPU 写，再发布事件和完成序号：等待事件的 CPU 不能先看见旧内存。
    for (int i = 0; i < s->ngw; i++) rp_buf_gpu_write_land(s->gw[i].pool_key, s->gw[i].id, d->status != NVN_GPU_DONE_FAILED);
    if (d->status != NVN_GPU_DONE_FAILED)   // 没执行的段不做任何成功回写
        for (int i = 0; i < s->n; i++) {
            if (s->p[i].report) {   // 计数器记录 = {计数值, 时间}（各 8 字节）。时间戳类优先取报告位置的校准 GPU 时刻；
                // 其余管线统计类计数值写 0（同 nvn_mtl.m 提交完成回调里的写法）。无时间戳能力或槽满时明确回落既有 guest tick。
                // 条件渲染开着时时间戳类的计数值也写 0，同真机（游戏拿两条报告的计数值做条件，见 rc_value）
                uint64_t t;
                const int timestamp = s->p[i].type == NVN_COUNTER_TYPE_TIMESTAMP || s->p[i].type == NVN_COUNTER_TYPE_TIMESTAMP_TOP;
                if (timestamp && d->status == NVN_GPU_DONE_FAULT) {
                    nvn_unimpl("timestamp", "fault", NULL); t = s2a_guest_tick();
                } else if (s->p[i].slot == UINT32_MAX) {
                    nvn_unimpl("timestamp", "slot_oom", NULL); t = s2a_guest_tick();
                } else if (s->p[i].ts) {
                    const nvn_gpu_timestamp_result *v = &s->p[i].ts->values[s->p[i].slot];
                    if (!v->valid || !s2a_guest_tick_from_host_ns(v->host_ns, &t)) {
                        nvn_unimpl("timestamp", "result_unavailable", NULL); t = s2a_guest_tick();
                    }
                } else t = s2a_guest_tick(); // 无能力 / 超额：明确计数的既有回落
                uint64_t rec[2] = {(s->p[i].type == NVN_COUNTER_TYPE_TIMESTAMP || s->p[i].type == NVN_COUNTER_TYPE_TIMESTAMP_TOP) && !s2a_nvn_render_cond() ? t : 0, t};
                memcpy((void *)(uintptr_t)s->p[i].report, rec, sizeof rec);
                continue;
            }
            if (s->p[i].mode & 1) __atomic_fetch_add((uint32_t *)s->p[i].val, s->p[i].v, __ATOMIC_SEQ_CST);
            else __atomic_store_n((uint32_t *)s->p[i].val, s->p[i].v, __ATOMIC_SEQ_CST);
            evq_landed(s->p[i].val);
        }
    else { red("提交段失败，本段的事件 / 计数器不回写：%s", d->why ? d->why : "?"); for (int i = 0; i < s->n; i++) if (!s->p[i].report && s->p[i].val) evq_landed(s->p[i].val); }
    // 遮挡计数：自上次复位以来通过的样本数是队列上的累计值。按槽号顺序把本段各槽加进累计；复位 / 报告事件落在「它发生时已经开过的槽」之后。
    // 段按提交顺序完成，累计值只在这里（完成回调）动。失败的段：槽值当 0，报告不写。
    { uint64_t acc = g_occ_acc; uint32_t n = d->status != NVN_GPU_DONE_FAILED && d->occlusion ? d->nocclusion : 0; int e = 0;
      const uint64_t *occ = d->occlusion;
      if (s->oc && d->status != NVN_GPU_DONE_FAILED) {   // 拆过的提交：把最后一段的结果并进去，按整次提交的槽号走
          for (uint32_t i = 0; i < n && s->occ_base + i < 2048; i++) s->oc[s->occ_base + i] = d->occlusion[i];
          if (s->occ_base + n > s->noc) s->noc = s->occ_base + n < 2048 ? s->occ_base + n : 2048;
          occ = s->oc; n = s->noc; }
      for (uint32_t i = 0; i <= n || e < s->noe; i++) {
          for (; e < s->noe && s->oe[e].pos <= i; e++) {
              if (!s->oe[e].report) acc = 0;
              else if (d->status != NVN_GPU_DONE_FAILED) { uint64_t rec[2] = {acc, s2a_guest_tick()}; memcpy((void *)(uintptr_t)s->oe[e].addr, rec, sizeof rec); }
          }
          if (i < n) acc += occ[i];
          if (i >= n && e >= s->noe) break;
      }
      g_occ_acc = acc; }
    if (s->fence) { uint64_t f = __atomic_load_n(&g_done_fence, __ATOMIC_RELAXED); if (s->fence > f) __atomic_store_n(&g_done_fence, s->fence, __ATOMIC_RELEASE); }
    sub_release(s);
}
// 最后一段没交成的提交（开段失败）：它的回写、事件、计数器都不做（同「提交段失败」），登记过的 GPU 写按失败落地。
// 中途回调与录制者各持引用，原子减到零者释放，避免 orphan 发布后再读已释放内存。
static void sub_release(struct sub *s) {
    if (__atomic_sub_fetch(&s->refs, 1, __ATOMIC_ACQ_REL)) return;
    ts_free(s); free(s->gw); free(s->oe); free(s->p); free(s->oc); free(s);
}
static void light_done(void *user, const nvn_gpu_done *d) { (void)user; (void)d; }   // 补点亮栅栏的空段：没有副作用要写回
static void sub_orphan(struct sub *s) {
    for (int i = 0; i < s->ngw; i++) rp_buf_gpu_write_land(s->gw[i].pool_key, s->gw[i].id, 0);
    for (int i = 0; i < s->n; i++) if (!s->p[i].report && s->p[i].val) evq_landed(s->p[i].val);
    sub_release(s);
}

// ---------- 遮挡计数（NVN_COUNTER_TYPE_SAMPLES_PASSED；nvn_mtl.m @950 一带） ----------
// NVN 语义：通过的样本数是队列上的累计值——ResetCounter 清零，之后每笔绘制往上加，ReportCounter 在 GPU 做到那里时把当时的累计值写出去。
// 做法同 iOS：计数期间每个通道用一个新槽（不指望跨通道累加），报告之后换新槽；各槽的值在段完成时按顺序加起来（sub_done）。
// 游戏第一次碰这个计数器的那一段没有声明槽（开段时还不知道）：复位时就地交段，后半段带槽，复位之后的绘制照计（occ_first_reset_cut）。
enum { OCC_SLOTS = 2048 };
static int g_occ_used, g_occ_counting, g_occ_seg, g_occ_cur = -1, g_occ_pass; static uint32_t g_occ_next, g_occ_base;   // g_occ_base：当前这一段的第一个槽号（中途交段之后不是 0）
static void occ_event(int report, uint64_t addr) {
    struct sub *s = g_sub; if (!s) return;
    if (s->noe == s->oecap) { int cap = s->oecap ? s->oecap * 2 : 16; struct occ_ev *n = realloc(s->oe, (size_t)cap * sizeof *n); if (!n) { red("%s", "遮挡计数：事件表扩不了，这条复位 / 报告丢了"); return; } s->oe = n; s->oecap = cap; }
    s->oe[s->noe++] = (struct occ_ev){g_occ_next, (uint32_t)report, addr};
}
static void occ_stop(nvn_gpu_cmd c) { if (g_occ_cur >= 0 && c && rp_pass_is_open()) nvn_gpu_occlusion(c, -1); g_occ_cur = -1; }
int rp_occl_want(void) { return g_occ_counting && g_occ_seg; }                       // 开通道时：这个通道要不要声明遮挡计数
void rp_occl_pass_opened(int declared) { g_occ_pass = declared; g_occ_cur = -1; }
void rp_occl_pass_closed(void) { g_occ_pass = 0; g_occ_cur = -1; }                   // 后端在通道结束时自己收掉开着的槽
void rp_occl_pause(nvn_gpu_cmd c) { occ_stop(c); }                                   // 通道里按矩形清之前：清除不是绘制，不计进去
void rp_occl_draw(nvn_gpu_cmd c) {                                                   // 每笔绘制之前
    if (g_occ_cur >= 0 || !g_occ_pass || !g_occ_counting) return;
    if (g_occ_next >= OCC_SLOTS) { nvn_unimpl("occl", "slots_exhausted", NULL); return; }
    g_occ_cur = (int)g_occ_next++; nvn_gpu_occlusion(c, g_occ_cur - (int)g_occ_base);
}
static void seg_cut(int next_occ);
// 第一次复位落在没声明槽的段里（开段时还不知道游戏用这个计数器）：就地交段，后半段开成带槽的新段，复位之后的绘制照计
// （同 iOS nvn_mtl.m 第一次复位就地拆通道）。前半段没有槽，不进 mids。中间值用完交不了时具名记账，这一段复位后不计。
static nvn_gpu_cmd occ_first_reset_cut(nvn_gpu_cmd c) {
    if (g_occ_seg || !g_sub || !c || c != g_cmd) return c;
    if (g_mid >= SUB_STEP - 4) { nvn_unimpl("occl", "first_reset_not_counted", NULL); return c; }
    rp_pass_flush(c);
    seg_cut(1);
    return g_cmd;
}
static void occ_reset(nvn_gpu_cmd c) { g_occ_used = 1; c = occ_first_reset_cut(c); occ_stop(c); g_occ_counting = 1; occ_event(0, 0); }
static void occ_report(nvn_gpu_cmd c, uint64_t addr) { g_occ_used = 1; occ_stop(c); occ_event(1, addr); }

// ---------- 条件渲染（nvn_mtl.m @893–@945 rc_*） ----------
// 游戏拿两条计数器报告的计数值做条件（相等 / 不等才画）。回放时这些报告还没被 GPU 做到，内存里是旧值：
// 时间戳类的计数值真机上是 0（本次提交里录到的、已提交还没完成的，都按 0 算）；别的计数器（遮挡查询等）写过的地址当「不知道」，照画——
// 遮挡剔除只是省工作量。判成不画的那一段里，绘制和清除都丢掉。两张表都不许丢项（丢了条件会读到 CPU 写的旧值）。
static int g_rc_skip;
static uint64_t *g_rc_pend; static uint32_t g_rc_npend, g_rc_pcap;
typedef struct { uint64_t addr, fence; } rc_sub;
static rc_sub *g_rc_sub; static uint32_t g_rc_nsub, g_rc_scap;
static uint64_t *g_rc_occ; static uint32_t g_rc_ocap, g_rc_on;
int rp_rc_skip(void) { return g_rc_skip; }
static void rc_retire(void) { uint64_t done = __atomic_load_n(&g_done_fence, __ATOMIC_ACQUIRE); uint32_t n = 0; for (uint32_t i = 0; i < g_rc_nsub; i++) if (g_rc_sub[i].fence > done) g_rc_sub[n++] = g_rc_sub[i]; g_rc_nsub = n; }
static void rc_commit(uint64_t fence) {
    rc_retire();
    uint32_t need = g_rc_nsub + g_rc_npend;
    if (need > g_rc_scap) { uint32_t cap = g_rc_scap ? g_rc_scap : 256; while (cap < need) cap *= 2; rc_sub *p = realloc(g_rc_sub, (size_t)cap * sizeof *p); if (!p) { red("%s", "条件渲染：已提交的时间戳报告表扩不了"); return; } g_rc_sub = p; g_rc_scap = cap; }
    for (uint32_t i = 0; i < g_rc_npend; i++) g_rc_sub[g_rc_nsub++] = (rc_sub){g_rc_pend[i], fence};
}
static int rc_occ_has(uint64_t a) { if (!g_rc_ocap) return 0; for (uint32_t i = (uint32_t)(a >> 4) & (g_rc_ocap - 1);; i = (i + 1) & (g_rc_ocap - 1)) { if (g_rc_occ[i] == a) return 1; if (!g_rc_occ[i]) return 0; } }
static void rc_occ_add(uint64_t a) {
    if (!a || rc_occ_has(a)) return;
    if ((g_rc_on + 1) * 2 > g_rc_ocap) { uint32_t oc = g_rc_ocap, nc = oc ? oc * 2 : 4096; uint64_t *old = g_rc_occ, *t = calloc(nc, 8); if (!t) { red("%s", "条件渲染：查询地址表扩不了"); return; }
        for (uint32_t k = 0; k < oc; k++) if (old[k]) { uint32_t i = (uint32_t)(old[k] >> 4) & (nc - 1); while (t[i]) i = (i + 1) & (nc - 1); t[i] = old[k]; }
        g_rc_occ = t; g_rc_ocap = nc; free(old); }
    uint32_t i = (uint32_t)(a >> 4) & (g_rc_ocap - 1); while (g_rc_occ[i]) i = (i + 1) & (g_rc_ocap - 1);
    g_rc_occ[i] = a; g_rc_on++;
}
static void rc_note(uint64_t a, int timestamp) {
    if (!timestamp) { rc_occ_add(a); return; }
    for (uint32_t i = 0; i < g_rc_npend; i++) if (g_rc_pend[i] == a) return;
    if (g_rc_npend == g_rc_pcap) { uint32_t nc = g_rc_pcap ? g_rc_pcap * 2 : 256; uint64_t *t = realloc(g_rc_pend, (size_t)nc * 8); if (!t) { red("%s", "条件渲染：时间戳报告表扩不了"); return; } g_rc_pend = t; g_rc_pcap = nc; }
    g_rc_pend[g_rc_npend++] = a;
}
static int rc_value(uint64_t a, uint64_t *v) {   // 0 = 回放这一刻不知道
    if (rc_occ_has(a)) return 0;
    for (uint32_t i = g_rc_npend; i-- > 0;) if (g_rc_pend[i] == a) { *v = 0; return 1; }
    for (uint32_t i = g_rc_nsub; i-- > 0;) if (g_rc_sub[i].addr == a) { if (g_rc_sub[i].fence > __atomic_load_n(&g_done_fence, __ATOMIC_ACQUIRE)) { *v = 0; return 1; } break; }   // 已完成：之后 CPU 写的算数
    memcpy(v, (const void *)(uintptr_t)a, 8); return 1;
}
static void rc_cond(const p_render_cond *rc) {
    if (rc->mode >= 2) { g_rc_skip = rc->mode == 3; return; }
    uint64_t x = 0, y = 0; int known = rc_value(rc->addr, &x) & rc_value(rc->addr + 16, &y);
    g_rc_skip = known && (rc->mode ? x == y : x != y);
}

void rp_exec_reset(void) {   // 会话收尾：遮挡计数与条件渲染的账清掉
    g_occ_used = g_occ_counting = g_occ_seg = g_occ_pass = 0; g_occ_cur = -1; g_occ_next = 0; g_occ_acc = 0;
    g_rc_skip = 0; g_rc_npend = g_rc_nsub = 0; if (g_rc_occ) memset(g_rc_occ, 0, (size_t)g_rc_ocap * 8); g_rc_on = 0;
}

void nvn_be_sub_begin(void) {
    g_sub = calloc(1, sizeof *g_sub);
    if (g_sub) g_sub->refs = 1;
    rc_retire(); g_rc_npend = 0; g_rc_skip = 0;
    g_occ_seg = g_occ_used; g_occ_next = 0; g_occ_base = 0; g_occ_cur = -1; g_occ_pass = 0;
    nvn_gpu_err err = {0}; nvn_gpu_cmd_desc d = {g_occ_seg ? OCC_SLOTS : 0, "nvn submit"};
    g_cmd = NULL; g_pre = NULL; g_sub_serial++; g_seg_serial++; g_mid = 0; { uint64_t nd = 0, ns = 0; rp_draw_stats(&nd, &ns); g_split_base = nd; }
    if (!nvn_gpu_ok(nvn_gpu_cmd_begin(&d, &g_cmd, &err))) { g_cmd = NULL; static int said; if (!said++) red("开提交段失败（之后同样的失败不再逐条报）：%s", err.why); }
    rp_dirty_all();   // 新段：已发给后端的状态全部重发；rp_S / rp_R 不动
}

struct mid { struct ts_segment *ts; struct sub *s; uint32_t base; uint8_t counted; uint64_t t_commit; };   // counted：这次中途段持 s 的引用（完成回调里释放）；t_commit：提交时刻（算 GPU 忙）
static void mid_done(void *user, const nvn_gpu_done *d) {   // 中途交的段完成：遮挡槽的结果先攒进所属提交（它的最后一段还没完成：段按提交顺序完成）
    struct mid *m = user;
    if (m) ts_capture(m->ts, d);
    if (d->status == NVN_GPU_DONE_FAILED) red("中途交的段失败：%s", d->why ? d->why : "?");
    else { if (m) busy_done(m->t_commit, now_ns());
        if (m && m->s->oc && d->occlusion) { for (uint32_t i = 0; i < d->nocclusion && m->base + i < 2048; i++) m->s->oc[m->base + i] = d->occlusion[i];
            uint32_t end = m->base + d->nocclusion < 2048 ? m->base + d->nocclusion : 2048; if (end > m->s->noc) m->s->noc = end; } }
    if (m && m->counted) sub_release(m->s);
    free(m);
}
// 中途先交一段：这次提交回放到这里为止录下的命令先交给 GPU 去做，回放接着往下录进新的一段。
// 一整次提交回放完才交的话，CPU 回放时 GPU 闲着、GPU 做的时候游戏线程（多半接着就等这次提交做完）闲着，两头串着干。
// 只在通道外、换渲染目标之后交；用了遮挡计数的提交不拆（查询池按段建）。回写、事件、同步对象都挂在最后一段上，语义不变。
// 什么时候交：换渲染目标时，自上次交段起画够了 SPLIT_DRAWS 笔。
// 做法来自安卓模拟器 Vulkan 后端的自动提交（compat/tree/src/Ryujinx.Graphics.Vulkan/AutoFlushCounter.cs：换帧缓冲时按时间与笔数交）。
// 它的阈值（10 笔、1 毫秒，以及「快交模式」下通道中间也交）照搬过来在真机上不行：这边交一段要把状态全部重发、另开一段，
// 固定成本比它高，标题画面每帧交到 10–15 段、回放一度每帧 178 毫秒，进了「快交模式」每帧一百多段。
// 按笔数、只在换渲染目标处交，是真机上量过有效的形态（3D 那款场景每帧约 2000 笔、交 7 段：12.6 → 20–23 帧）。
// 调试开关 nvk_split 改每段的笔数，0 = 不交（整次提交只交一段）。
int rp_split_draws = 300;   // 每段的笔数（用例改小了测）
static void sub_split(void) {
    int thr = nvn_plat_flag("nvk_split", rp_split_draws);
    if (thr <= 0 || !g_cmd || !g_sub || g_mid >= SUB_STEP - 4 || rp_pass_is_open()) return;
    uint64_t nd = 0, ns = 0; rp_draw_stats(&nd, &ns);
    if (nd - g_split_base < (uint64_t)thr) return;
    g_split_base = nd;
    seg_cut(g_occ_seg);
}
// 中途交段本体（sub_split 与第一次遮挡复位共用）：先交当前段，再开新段。交出去的这一段进不进 mids 看它自己声明没声明槽（g_occ_seg），
// next_occ 是新段要不要声明槽。调用方保证 g_cmd / g_sub 在、通道已收、中间值没用完。
static void seg_cut(int next_occ) {
    struct mid *m = calloc(1, sizeof *m);
    if (!m) { nvn_unimpl("timestamp", "segment_context_oom", NULL); return; } // 保留当前段，不丢捕获入口
    nvn_gpu_err err = {0};
    if (g_pre) { nvn_gpu_cmd pc = g_pre; g_pre = NULL; if (!nvn_gpu_ok(nvn_gpu_cmd_commit(pc, g_fence + ++g_mid, pre_done, pre_note_make(), &err))) red("前置段提交失败：%s", err.why); }
    nvn_gpu_cmd c = g_cmd; g_cmd = NULL;
    if (m) { m->s = g_sub; m->ts = g_sub->ts_current; m->base = g_occ_base; m->t_commit = now_ns(); }
    if (g_occ_seg && !g_sub->oc) g_sub->oc = calloc(2048, sizeof *g_sub->oc);
    __atomic_add_fetch(&g_sub->refs, 1, __ATOMIC_ACQ_REL); m->counted = 1;
    g_sub->ts_current = NULL;
    if (!nvn_gpu_ok(nvn_gpu_cmd_commit(c, g_fence + ++g_mid, mid_done, m, &err))) red("中途交段失败：%s", err.why);
    pf_add(RP_PERF_SUBS, 1);
    g_occ_base = g_occ_next; g_occ_cur = -1; g_seg_serial++;
    g_occ_seg = next_occ;
    nvn_gpu_cmd_desc d = {g_occ_seg ? OCC_SLOTS : 0, "nvn submit"};
    if (!nvn_gpu_ok(nvn_gpu_cmd_begin(&d, &g_cmd, &err))) { g_cmd = NULL; red("中途交段后开新段失败：%s", err.why); }
    rp_dirty_all();
}

uint64_t nvn_be_sub_commit(void) {
    struct sub *s = g_sub; g_sub = NULL;
    rp_pass_flush(g_cmd);   // 打开的通道与待折清除不跨提交
    if (!g_cmd) {   // 没有段（开段失败，或中途交段之后开新段失败）：副作用无处挂，按失败丢弃（不写假成功）
        if (s) sub_orphan(s);
        if (g_pre) { nvn_gpu_cmd_abort(g_pre); g_pre = NULL; }
        // 时间线照样往前走一格：这次提交里的同步对象已经按 g_fence + SUB_STEP 发布（OP_FENCE_SYNC），中途交出去的段也已经用掉了这一格里的中间值。
        // 不走的话，下一次提交会把同一批值再用一遍（后端要求严格递增）。
        // 这一格还要有人点亮（审计 P1-174）：再开一个空段、以这一格的值提交，做完时完成值推到这一格，等它的游戏线程不必等下一次提交；
        //   游戏若先等这一格再发下一次提交，不点亮就互等。空段也开不出来时后端已在失败 / 关闭 / 内存耗尽，这一格按后端的失败口径处理，只报一次红。
        const uint64_t f = g_fence + SUB_STEP;
        nvn_gpu_err err = {0}; nvn_gpu_cmd_desc d = {0, "nvn submit (light fence)"}; nvn_gpu_cmd ec = NULL;
        if (!nvn_gpu_ok(nvn_gpu_cmd_begin(&d, &ec, &err)) || !ec) { static int said; if (!said++) red("开段失败后补点亮栅栏的空段也开不出来（之后同样的失败不再逐条报）：%s", err.why); }
        else if (!nvn_gpu_ok(nvn_gpu_cmd_commit(ec, f, light_done, NULL, &err))) red("补点亮栅栏的空段提交失败：%s", err.why);
        g_fence = f;
        return g_fence;
    }
    nvn_gpu_err err = {0}; uint64_t f = g_fence + SUB_STEP;
    if (g_pre) { nvn_gpu_cmd pc = g_pre; g_pre = NULL; if (!nvn_gpu_ok(nvn_gpu_cmd_commit(pc, g_fence + ++g_mid, pre_done, pre_note_make(), &err))) red("前置段提交失败：%s", err.why); }
    nvn_gpu_cmd c = g_cmd; g_cmd = NULL;
    // 契约：无论成败 done 恰好调一次（失败以 FAILED 调），所以 s 一定由 sub_done 释放
    uint64_t t0 = now_ns(); if (s) { s->t_commit = t0; s->fence = f; s->occ_base = g_occ_base; }
    if (s && (s->n || s->noe || s->ngw)) __atomic_store_n(&g_wait_effect_fence, f, __ATOMIC_RELEASE);
    if (s && (s->nfx || s->noe || s->ngw)) g_effect_fence = f;   // 这次提交做完时有东西要写回游戏内存（事件、时间戳以外的计数器报告、遮挡结果、GPU 写的缓冲）
    if (s && (s->n || s->noe || s->ngw)) { pf_add(RP_PERF_FX_SUBS, 1); pf_add(RP_PERF_FX_OCC, (uint64_t)s->noe); pf_add(RP_PERF_FX_GW, (uint64_t)s->ngw); }   // 这次提交做完时有东西要写回游戏内存（事件、计数器报告、遮挡结果、GPU 写的缓冲）
    rc_commit(f);
    if (!nvn_gpu_ok(nvn_gpu_cmd_commit(c, f, sub_done, s, &err))) red("提交失败：%s", err.why);
    pf_add(RP_PERF_COMMIT_NS, now_ns() - t0); pf_add(RP_PERF_SUBS, 1);
    g_fence = f;
    rp_debug_dump_poll(&g_fence);   // 调试开关 nvk_dump：有登记才做事
    return f;
}

// nvk_sync_lag=3：每帧只放行一次同步等待的额度。上屏时补一次，之后第一次 SyncWait 不真等，其余照旧。
// 用意：让下一帧的 CPU 回放与这一帧的显卡收尾重叠，同时保住帧内的新鲜度（帧内那几次等待仍然真等，
// 游戏的遮挡计数/条件判定拿到的是本帧已做完的结果），比「一律不等」轻得多。
static int g_lag_budget;
void rp_sync_lag_present(void) { static int on = -1; if (on < 0) on = nvn_plat_flag("nvk_sync_lag", 0) == 3; if (on) __atomic_store_n(&g_lag_budget, 1, __ATOMIC_RELEASE); }
uint64_t nvn_be_last_fence(void) { return g_fence; }
uint64_t rp_sub_fence(void) { return g_fence + SUB_STEP; }   // 正在回放的这次提交最后一段的栅栏值（它中途先交的段取的值都比这个小）
int rp_fence_done(uint64_t f) { return __atomic_load_n(&g_done_fence, __ATOMIC_ACQUIRE) >= f; }
// 游戏调 QueueFinish 时要等到哪个栅栏值（前端在提交锁里取值，出了锁再等）。
// 真机上 Finish 等的是「显卡把已提交的都做完」。游戏能观察到的只有两样：做完时写回它内存的东西，和它之后再提交的活排在后面。
// 有的游戏每帧呈现前都调一次：回放完一帧之后在这里再等显卡把这一帧做完，显卡这一帧的活和下一帧的回放完全串着。
// 开关 nvk_finish_lag（缺省 0：等到最后一次提交；重叠档显式启用）：
//   重叠档会为用到的池保留两份完整镜像；大池时显存代价不可忽略，因此默认保留真实等待。
//   原重叠档的单款稳定场景曾有 28.2 → 29.2–29.6 帧读数，不代表所有池尺寸都有内存余量。
//   1 = 只等到「上一次 Finish 时的最后一次提交」和「最近一次有东西要写回的提交」里靠后的那个，显卡上最多压着一帧的活，
//       下一帧的回放与这一帧的显卡工作重叠。「有东西要写回」不算时间戳报告：它是测量值，游戏 Finish 之后读到的是上一帧的时间戳
//       （用它调动态分辨率的游戏晚一帧得到反馈）；事件、遮挡结果、别的计数器、显卡写的缓冲照等，一样不少；
//   2 = 诊断档：什么回写都不等。回写照常在提交做完时落地，游戏最多晚一帧看到。只用来量上限，不是产品行为。
// 配套在 rp_buf.c：每次这样放行一帧，池镜像换到另一份（rp_buf_frame_flip），这一帧直接写的那份显卡已经不读了。
void rp_buf_frame_flip(void);
uint64_t nvn_be_finish_publish(void) {
    uint64_t last = g_fence; int lag = nvn_plat_flag("nvk_finish_lag", 0);
    if (!lag) { g_finish_prev = last; return last; }
    uint64_t t = lag == 2 || g_finish_prev > g_effect_fence ? g_finish_prev : g_effect_fence;
    g_finish_prev = last;
    if (t < last) { rp_buf_frame_flip(); pf_add(RP_PERF_FIN_SKIP, (last - t) / SUB_STEP); }   // 有提交没等：它可能还在读当前这份镜像
    return t;
}
// Finish 的等待单独记账：WAIT_* 记的是游戏主动等同步对象（nvnSyncWait 等），FINISH 记 QueueFinish。
// 分开才知道每帧 27–38 毫秒的等围栏里各占多少——两条路的根治法不一样（见 nvn_be_finish_publish 的开关说明）。
void nvn_be_finish_wait(uint64_t fence) {
    if (!fence) return;
    uint64_t t0 = now_ns();
    nvn_gpu_rc r = nvn_gpu_fence_wait(fence, 5000000000ull, NULL);
    pf_add(RP_PERF_WAIT_FIN_N, 1); pf_add(RP_PERF_WAIT_FIN_NS, now_ns() - t0);
    (void)r;   // 时间线已失败时这里也等不到：失败本身已在 sub_done 报红，Finish 不因此卡游戏线程
}

// WAIT_* 记的是游戏主动等同步对象的次数 / 耗时。入口先看这段活是不是早就做完（rp_fence_done）：是的话不必再下去等，
// 但仍照旧记一次 WAIT_N / WAIT_NS（耗时只含这次判定），另记一个 WAIT_ALREADY_N——它不为 0 说明我们把已完成的等待也当成了阻塞在等。
static int g_wrote_since_wait;   // 本轮等待之后有没有「显卡写游戏缓冲」的活（定义在 rp_post_gpu_write_rows 上面）
int nvn_be_wait(uint64_t fence, uint64_t timeout_ns) {
    if (!fence) return 1;
    uint64_t t0 = now_ns();
    if (rp_fence_done(fence)) { pf_add(RP_PERF_WAIT_NS, now_ns() - t0); pf_add(RP_PERF_WAIT_N, 1); pf_add(RP_PERF_WAIT_ALREADY_N, 1); return 1; }
    {   // 开关 debug.s2a.nvk_sync_lag（缺省 0 = 旧行为：真等）：
        //   1 = 允许「最多一次提交还在显卡上飞」：等的时候若这一栅栏只领先已完成值一格就不真等（返回已满足），
        //       下一次提交前换一份池镜像（照 nvk_finish_lag 的做法，见 rp_buf_frame_flip），让 CPU 回放与显卡执行重叠。
        //       代价：游戏在这之后读 GPU 回写的内存最多晚一次提交看到。两份镜像决定了这里只能放行一格。
        //   2 = 诊断档：一律不等（量重叠上限；池镜像只有两份，可能读错内容，不用于出货）。
        // 显式重叠档也只允许没有待落地副作用的提交重叠。不能以“只晚一帧”为由放行缓冲写：
        // CPU 在等待成功后复用池时，完成回调仍会把旧镜像写回这个地址（见坑记录 SyncWait 回写覆盖）。
        static int lag = -1; if (lag < 0) lag = nvn_plat_flag("nvk_sync_lag", 0);
        if (lag > 0) {
            uint64_t done = __atomic_load_n(&g_done_fence, __ATOMIC_ACQUIRE);
            uint64_t ahead = fence > done ? (fence - done + SUB_STEP - 1) / SUB_STEP : 0;
            int allow = (uint64_t)lag >= ahead || lag >= 2;
            if (lag == 3) {   // 每帧一次：从上屏之后补的额度里扣，扣完就真等
                if (__atomic_load_n(&g_lag_budget, __ATOMIC_ACQUIRE) > 0 && __atomic_sub_fetch(&g_lag_budget, 1, __ATOMIC_ACQ_REL) >= 0) allow = 1;
                else allow = 0;
            }
            if (lag == 4) {   // 数据相关：显卡这一栅栏之前有没有写过游戏缓冲
                allow = (ahead == 0) || !__atomic_load_n(&g_wrote_since_wait, __ATOMIC_ACQUIRE);
            }
            // 等待成功之后游戏可以立刻复用池内存。尚未落地的 GPU 写、事件或遮挡结果
            // 不能放行：双镜像只保护 GPU 读，不会阻止完成回调覆盖新的 CPU 写。
            // 时间戳同样会覆盖游戏内存，SyncWait 不能像 Finish 一样排除它；只读提交仍保留重叠。
            if (__atomic_load_n(&g_wait_effect_fence, __ATOMIC_ACQUIRE) > done) allow = 0;
            if (allow) { rp_buf_frame_flip(); pf_add(RP_PERF_WAIT_NS, now_ns() - t0); pf_add(RP_PERF_WAIT_N, 1); pf_add(RP_PERF_WAIT_FAKED_N, 1); return 1; }
        } }
    nvn_gpu_rc r = nvn_gpu_fence_wait(fence, timeout_ns, NULL);
    __atomic_store_n(&g_wrote_since_wait, 0, __ATOMIC_RELEASE);   // 真等过：显卡写的缓冲已经落地
    pf_add(RP_PERF_WAIT_NS, now_ns() - t0); pf_add(RP_PERF_WAIT_N, 1);
    // 时间线已失败：再等也不会完成。按「已结束」放行，让游戏线程不死等；失败本身已在 sub_done 报红
    return nvn_gpu_ok(r) || r.code == NVN_GPU_E_FAILED || r.code == NVN_GPU_E_DEVICE;
}

// ---------- 诊断：GPU 等事件（OP_SIGNAL_EVENT + NVN_EV_WAIT）在回放到它时满足没有（不改行为，只记数） ----------
// 本层把游戏所有 NVN 队列按提交顺序回放进同一条 Vulkan 队列，等事件未接（直接往下执行）。若等待回放时事件既没满足、
// 也没有已回放未完成的 GPU 侧信号能让它满足，说明写它的信号还在别的队列后面的提交里：等待方跑到了它所等的工作前面
// （nvn_xqueue.inc 头注释里的同一类错）。A9080 上道具每局随机错色，这里给出「是否真有越序」的读数。
#define EVQ_MAX 512
static pthread_mutex_t g_evq_mu = PTHREAD_MUTEX_INITIALIZER;
static struct { volatile uint32_t *val; uint32_t mode, v; } g_evq[EVQ_MAX];   // 已回放、完成回调还没落地的 GPU 侧事件写，按回放顺序
static int g_nevq, g_evq_over;
static uint64_t g_evw_n, g_evw_met, g_evw_inflight, g_evw_unmet;
static void evq_add(volatile uint32_t *val, uint32_t mode, uint32_t v) {
    pthread_mutex_lock(&g_evq_mu);
    if (g_nevq < EVQ_MAX) { g_evq[g_nevq].val = val; g_evq[g_nevq].mode = mode; g_evq[g_nevq].v = v; g_nevq++; } else g_evq_over = 1;
    pthread_mutex_unlock(&g_evq_mu);
}
static void evq_landed(volatile uint32_t *val) {
    pthread_mutex_lock(&g_evq_mu);
    for (int i = 0; i < g_nevq; i++) if (g_evq[i].val == val) { memmove(&g_evq[i], &g_evq[i + 1], (size_t)(g_nevq - i - 1) * sizeof g_evq[0]); g_nevq--; break; }
    if (!g_nevq) g_evq_over = 0;
    pthread_mutex_unlock(&g_evq_mu);
}
static int ev_cond(uint32_t cur, uint32_t mode, uint32_t v) { return mode == 1 ? (int32_t)(cur - v) >= 0 : cur == v; }   // NVN_EVENT_WAIT_MODE_EQUAL 0 / GEQUAL_WRAP 1
// 见过的事件：录过 GPU 侧信号（hle 录制时 nvn_be_event_gpu_recorded）/ CPU 写过（nvnEventSignal → nvn_be_event_written）。照 nvn_mtl.m g_eva：
// 只由 GPU 侧信号写的事件，等待没满足 = 写它的信号还在别的队列后面的提交里 → 停住这条队列（跨队列段）；CPU 写过的不停（CPU 之后才写，停住只会白等）。
#define EVA_MAX 256
static struct { volatile uint32_t *val; uint8_t gpu, cpu; } g_eva[EVA_MAX]; static int g_neva;
static int eva_at(volatile uint32_t *val) {   // 持 g_evq_mu；表满 -1
    for (int i = 0; i < g_neva; i++) if (g_eva[i].val == val) return i;
    if (g_neva == EVA_MAX) return -1;
    g_eva[g_neva].val = val; g_eva[g_neva].gpu = g_eva[g_neva].cpu = 0; return g_neva++;
}
void nvn_be_event_gpu_recorded(volatile uint32_t *val) { if (!val) return; pthread_mutex_lock(&g_evq_mu); int a = eva_at(val); if (a >= 0) g_eva[a].gpu = 1; pthread_mutex_unlock(&g_evq_mu); }
void nvn_be_event_written(volatile uint32_t *val) { if (!val) return; pthread_mutex_lock(&g_evq_mu); int a = eva_at(val); if (a >= 0) g_eva[a].cpu = 1; pthread_mutex_unlock(&g_evq_mu); }
// 叠上已回放、还没落地的 GPU 侧信号之后的事件值（这些信号在 GPU 上排在之后回放的等待前面）
static uint32_t ev_now_locked(volatile uint32_t *val) { uint32_t cur = *val; for (int i = 0; i < g_nevq; i++) if (g_evq[i].val == val) cur = (g_evq[i].mode & 1) ? cur + g_evq[i].v : g_evq[i].v; return cur; }
static uint32_t ev_now(volatile uint32_t *val) { pthread_mutex_lock(&g_evq_mu); uint32_t c = ev_now_locked(val); pthread_mutex_unlock(&g_evq_mu); return c; }
static int xq_may_park(const uint8_t *next, volatile uint32_t *val);   // 跨队列段
enum { XQ_MAX = 16, XQ_UNWIND_MAX = 64, XQ_WATCHDOG = 256 };
static int g_xq_unwind;                                   // 1 = 当前回放停在一个等待上，正在往外收续点
static volatile uint32_t *g_xq_pval;                      // 停住的那个等待（ev_wait 设）
static uint32_t g_xq_pmode, g_xq_pv;
static const uint8_t *g_xq_uc[XQ_UNWIND_MAX]; static int g_xq_nuc, g_xq_ucover;   // 往外收的续点，最里层在前
static void xq_unwind_push(const uint8_t *p) { if (g_xq_nuc < XQ_UNWIND_MAX) g_xq_uc[g_xq_nuc++] = p; else g_xq_ucover = 1; }
static uint64_t g_evw_cpu_skip;
// 回放 OP_SIGNAL_EVENT + NVN_EV_WAIT。返回 1 = 停住当前队列（调用方收住回放、往外收集续点）；0 = 照旧往下执行
static int ev_wait(volatile uint32_t *val, uint32_t mode, uint32_t v, const uint8_t *next) {
    if (!val) return 0;
    pthread_mutex_lock(&g_evq_mu);
    uint32_t mem = *val, cur = ev_now_locked(val); int over = g_evq_over;
    int a = eva_at(val), gpu_only = a >= 0 && g_eva[a].gpu && !g_eva[a].cpu;
    pthread_mutex_unlock(&g_evq_mu);
    uint64_t n = ++g_evw_n; int park = 0;
    if (ev_cond(mem, mode, v)) g_evw_met++;
    else if (ev_cond(cur, mode, v) || over) g_evw_inflight++;
    else {
        uint64_t u = ++g_evw_unmet;
        if (u <= 6) { char m[240]; snprintf(m, sizeof m, "GPU 等事件越序：事件 %p 方式 %u 等 %u，内存值 %u、叠上在途信号 %u，回放到等待时没有已回放的信号能满足它（第 %llu 次；%s）",
                                         (void *)val, mode, v, mem, cur, (unsigned long long)u, gpu_only ? "只由 GPU 侧信号写" : "CPU 写过或未见信号录制");
                      nvn_plat_log(NVN_PLAT_LOG_INFO, "replay", m); }
        if (gpu_only) { park = xq_may_park(next, val); if (park) { g_xq_pval = val; g_xq_pmode = mode; g_xq_pv = v; g_xq_unwind = 1; } }
        else g_evw_cpu_skip++;
    }
    if (n == 64 || !(n % 4096)) { char m[240]; snprintf(m, sizeof m, "GPU 等事件统计：共 %llu 次；回放时已满足 %llu，靠在途信号满足 %llu，越序（无信号）%llu，其中 CPU 写过不停 %llu",
                                                       (unsigned long long)n, (unsigned long long)g_evw_met, (unsigned long long)g_evw_inflight, (unsigned long long)g_evw_unmet, (unsigned long long)g_evw_cpu_skip);
                                  nvn_plat_log(NVN_PLAT_LOG_INFO, "replay", m); }
    return park;
}
static uint64_t g_fx_types;
uint64_t rp_fx_report_types(void) { return __atomic_exchange_n(&g_fx_types, 0, __ATOMIC_RELAXED); }
static void post_event(volatile uint32_t *val, uint32_t mode, uint32_t v) {
    struct sub *s = g_sub; if (!s || !val) return;
    if (s->n == s->cap) { int cap = s->cap ? s->cap * 2 : 8; struct post *np = realloc(s->p, (size_t)cap * sizeof *np); if (!np) { red("%s", "回写表扩不了，这条事件 / 计数器回写丢了"); return; } s->p = np; s->cap = cap; }
    s->p[s->n++] = (struct post){.val=val, .mode=mode, .v=v}; s->nfx++; pf_add(RP_PERF_FX_EVENT, 1);
    evq_add(val, mode, v);
}
// 一笔读回可有多行与多个层：先全登记，再交给后端；失败撤销本笔全部登记。
// 仅登记真正写到的行，不把行间 / 片间填充覆盖回游戏内存。
// 数据相关重叠（nvk_sync_lag=4）：这一栅栏之后是否有「显卡会写游戏缓冲」的活。有 → 真等（游戏接下来要读它）；
// 没有（只画不写）→ 放行，让 CPU 回放与显卡执行重叠。计算派发写存储缓冲 / 存储图像时走 rp_post_gpu_write* 登记，这里就是信号源。
int rp_dbg_gw_find(uint64_t a, uint64_t n, uint64_t *serial, uint64_t *off, uint64_t *size, uint32_t *fmt, int *w, int *h, int *lv);   // rp_res.c（调试）
int rp_post_gpu_write_rows(uint64_t addr, uint64_t bytes, uint64_t row, uint64_t image, uint32_t rows, uint32_t images) {
    __atomic_store_n(&g_wrote_since_wait, 1, __ATOMIC_RELEASE);
    {   // 调试（nvk_drawlog）：显卡写游戏缓冲（存储缓冲 / 存储图像 / 拷贝）落进「GPU 写过的贴图」存储时记一行（前 300 条）。
        // 11-27：场景材质 256x256 BC 贴图只有第 4..8 级有数据、细级从没经上传或贴图拷贝写入——查是不是计算着色器把细级直接写进贴图内存
        static int on = -1, said; if (on < 0) on = nvn_plat_flag("nvk_drawlog", 0) != 0;
        uint64_t ser, off, size; uint32_t fmt; int w, h, lv;
        const uint64_t span = rows && images ? (images - 1) * image + (rows - 1) * row + (bytes < row || rows == 1 ? bytes : row) : bytes;
        if (on && said < 300 && rp_dbg_gw_find(addr, span ? span : bytes, &ser, &off, &size, &fmt, &w, &h, &lv)) {
            said++; char b[240];
            snprintf(b, sizeof b, "显卡写缓冲落进 GPU 写过的贴图存储 #%llu 格式 %#x %dx%d 级数 %d 存储 %llu 字节：写 +%llu 长 %llu（行 %llu×%u 片 %llu×%u）",
                     (unsigned long long)ser, (unsigned)fmt, w, h, lv, (unsigned long long)size, (unsigned long long)off, (unsigned long long)bytes,
                     (unsigned long long)row, rows, (unsigned long long)image, images);
            nvn_plat_log(NVN_PLAT_LOG_INFO, "tex", b);
        }
    }
    struct sub *s = g_sub; uint64_t count = (uint64_t)rows * images;
    if (!s || !bytes || !count || count > (uint64_t)(INT_MAX - s->ngw)) return 0;
    int start = s->ngw, need = start + (int)count;
    if (need > s->gwcap) {
        int cap = s->gwcap ? s->gwcap : 4;
        while (cap < need && cap <= INT_MAX / 2) cap *= 2;
        if (cap < need) cap = need;
        if ((size_t)cap > SIZE_MAX / sizeof *s->gw) return 0;
        struct gw_ev *n = realloc(s->gw, (size_t)cap * sizeof *n);
        if (!n) return 0;
        s->gw = n; s->gwcap = cap;
    }
    for (uint32_t z = 0; z < images; z++) for (uint32_t y = 0; y < rows; y++) {
        uint64_t key = 0, id = rp_buf_gpu_write_note(addr + (uint64_t)z * image + (uint64_t)y * row, bytes, &key);
        if (!id) {
            while (s->ngw > start) { struct gw_ev v = s->gw[--s->ngw]; rp_buf_gpu_write_land(v.pool_key, v.id, 0); }
            return 0;
        }
        s->gw[s->ngw++] = (struct gw_ev){key, id};
    }
    return 1;
}
int rp_post_gpu_write(uint64_t addr, uint64_t len) { return rp_post_gpu_write_rows(addr, len, len, len, 1, 1); }

static void post_report(uint64_t addr, uint32_t type) {
    struct sub *s = g_sub; if (!s || !addr) return;
    if (s->n == s->cap) { int cap = s->cap ? s->cap * 2 : 8; struct post *np = realloc(s->p, (size_t)cap * sizeof *np); if (!np) { red("%s", "回写表扩不了，这条事件 / 计数器回写丢了"); return; } s->p = np; s->cap = cap; }
    struct post p = {.report = addr, .type = type};
    if (type == NVN_COUNTER_TYPE_TIMESTAMP || type == NVN_COUNTER_TYPE_TIMESTAMP_TOP) {
        nvn_gpu_caps caps; nvn_gpu_caps_get(&caps);
        if (g_cmd && (caps.caps & NVN_GPU_CAP_REPORT_TIMESTAMP)) {
            if (!s->ts_current) {
#ifdef S2A_TEST_TS_ALLOC
                extern int s2a_test_fail_ts_alloc;
                struct ts_segment *t = s2a_test_fail_ts_alloc ? NULL : calloc(1, sizeof *t);
#else
                struct ts_segment *t = calloc(1, sizeof *t);
#endif
                if (t) { t->next = s->ts_head; s->ts_head = s->ts_current = t; }
                else { p.slot = UINT32_MAX; }
            }
            if (s->ts_current && s->ts_current->count < NVN_GPU_TIMESTAMP_SLOTS) {
                p.ts = s->ts_current; p.slot = p.ts->count++;
                rp_pass_flush(g_cmd); // 延后折叠的清除须先于这个报告；不跨报告位置重排
                nvn_gpu_timestamp(g_cmd, p.slot, type);
            }
        }
        if (!p.ts && p.slot != UINT32_MAX) __atomic_fetch_add(&g_ts_fallbacks, 1, __ATOMIC_RELAXED);
    }
    s->p[s->n++] = p; if (type != NVN_COUNTER_TYPE_TIMESTAMP && type != NVN_COUNTER_TYPE_TIMESTAMP_TOP) s->nfx++; pf_add(RP_PERF_FX_REPORT, 1); __atomic_fetch_or(&g_fx_types, 1ull << (type & 63), __ATOMIC_RELAXED);
}

void nvn_be_sub_index(const uint64_t *h, int n) { (void)h; (void)n; }     // 存储前瞻索引：通道规划接上时再建
void nvn_be_exec_rest(const uint64_t *h, int n) { (void)h; (void)n; }

// ---------- 主循环 ----------
static int rec_bad(op_hdr h) { return h.size < 8 || (h.size & 7) || h.op >= OP_NVN2_END_ || h.op == OP_BEGIN; }

// 逐命令类型的耗时（开关 nvk_exec_tm 打开时才记）：窗口末尾由 rp_exec_dump_ops 取前几名，看「其余」那部分到底是哪些命令占的。
static uint64_t g_op_ns[64];
void rp_exec_dump_ops(char *b, size_t n) {
    if (!n || !b) return;
    size_t o = 0; b[0] = 0;
    for (int r = 0; r < 6; r++) {
        int best = -1;
        for (int i = 0; i < 64; i++) if (g_op_ns[i] && (best < 0 || g_op_ns[i] > g_op_ns[best])) best = i;
        if (best < 0) break;
        o += (size_t)snprintf(b + o, n - o, "%s%s %.1f 毫秒", r ? "、" : "", rp_op_name((uint32_t)best), (double)g_op_ns[best] / 1e6);
        g_op_ns[best] = 0;
        if (o >= n) break;
    }
}
// 帧级账（给「长帧」日志用）：本帧回放花了多久、画了多少笔、提交几次。上屏那边发现帧间隔异常时取走打印。
static uint64_t g_fr_exec_ns, g_fr_draws, g_fr_subs;
void rp_frame_take(uint64_t *exec_ns, uint64_t *draws, uint64_t *subs) {
    *exec_ns = __atomic_exchange_n(&g_fr_exec_ns, 0, __ATOMIC_RELAXED);
    *draws = __atomic_exchange_n(&g_fr_draws, 0, __ATOMIC_RELAXED);
    *subs = __atomic_exchange_n(&g_fr_subs, 0, __ATOMIC_RELAXED);
}
// 长帧行：既有格式一字不动，末尾追一句「本帧」分项（只在 nvk_hitch_log 打开且帧间隔超阈值时由 [上屏] 调）。
// gap_ns：这一帧的帧间隔；exec_ns / draws / subs：上一帧的回放账（rp_frame_take）；fr：上一帧的分项（rp_fr_perf_take）。
// 合计 = 取程序 + 开通道 + 取管线 + 绑定 + 后端绘制 + 收尾（六项按顺序占一笔绘制的整段）；
// 「后端取与设」「管线缓存写盘」嵌套在取管线里，只作细分，不再加进合计（加了就是重复计）。
// 其余 = 回放 - 合计：回放里还没归因的部分（命令循环本身 / 不在绘制各步上的命令）。
// 线程：[上屏]。不取时刻、不分配；返回 snprintf 的返回值（截断时调用方可按它判）。
int rp_hitch_line(char *b, size_t n, uint64_t gap_ns, uint64_t exec_ns, uint64_t draws, uint64_t subs, const uint64_t fr[RP_FR_N]) {
    if (!b || !n) return 0;
    const uint64_t sum = fr[RP_FR_PROG] + fr[RP_FR_PASS] + fr[RP_FR_PIPE] + fr[RP_FR_BIND] + fr[RP_FR_DRAW] + fr[RP_FR_TAIL];
    return snprintf(b, n,
        "长帧 %.1f 毫秒（上一帧：回放 %.1f 毫秒、绘制 %llu 笔、提交 %llu 次）；本帧 取程序 %.2f、开通道 %.2f、取管线 %.2f（后端取设 %.2f、管线缓存写盘 %.2f）、绑定 %.2f、后端绘制 %.2f、收尾 %.2f 毫秒；合计 %.2f 毫秒（回放里其余 %.2f 毫秒）",
        (double)gap_ns / 1e6, (double)exec_ns / 1e6, (unsigned long long)draws, (unsigned long long)subs,
        (double)fr[RP_FR_PROG] / 1e6, (double)fr[RP_FR_PASS] / 1e6, (double)fr[RP_FR_PIPE] / 1e6,
        (double)fr[RP_FR_PGET] / 1e6, (double)fr[RP_FR_PLC] / 1e6,
        (double)fr[RP_FR_BIND] / 1e6, (double)fr[RP_FR_DRAW] / 1e6, (double)fr[RP_FR_TAIL] / 1e6,
        (double)sum / 1e6, (double)exec_ns / 1e6 - (double)sum / 1e6);
}
// 回放一条命令列表；返回这次调用花的时间（纳秒：只有 nvk_exec_tm 打开时才有值，给父层的 OP_CALL 账扣子列表用）。
// 语义：帧级回放耗时（长帧日志的「回放 xx 毫秒」）只在最外层（g_ret_n == 0，即 nvn_be_submit 直接调进来的那一次）
//   取一次时刻、在唯一出口（下面 out:）累加一次：OP_END 与坏记录（rec_bad）都走同一个出口，不会每层各加一次
//   （N 层放大 N 倍），也不会像修前 rec_bad 那条路漏计。里层的 OP_CALL 子列表不动帧级账——它的时间已经包括在
//   最外层的墙钟里。iOS 蓝本 nvn_mtl.m 的 nvn_be_exec 用显式返回栈（g_cstk_ret）逐条走，天然没有「每层各记一段」
//   的形态；这里把同一条口径做成结构：最外层取时刻 + 单点退出累加。
// 线程：[提交]（回放线程）；OP_CALL 的递归也在同一条线程上，嵌套深度记在 g_ret_n。
// 生命周期：无（只读命令流，写帧级账 / 逐命令账两个全局计数器）。
// 出错：没有失败路径；坏记录与深度超限按未接登记后照常结束本列表（不返回假成功）。
static uint64_t exec_list(const uint8_t *p) {
    static int inited; if (!inited) { inited = 1; rp_state_reset(); }
    if (!p) return 0;   // 没有列表：不取时刻、不计时（上沿允许 nvn_be_exec(NULL)）
    // 回放耗时按命令类别分（开关 debug.s2a.nvk_exec_tm，缺省 0）：绘制类 vs 其余（传输 / 整屏清除 / 派发 / 状态），
    // 用来判「回放总时长里有多少不在 rp_draw 的各步上」。取时刻本身有开销，只在量的时候开。
    static int tm = -1;
    if (tm < 0) tm = nvn_plat_flag("nvk_exec_tm", 0) != 0;
    const int outer = g_ret_n == 0;   // 最外层：帧级账只在这里记
    // 最外层为帧级账取时刻；里层只在逐命令计时打开时取，用来自报本层耗时（父层 OP_CALL 要扣掉子列表）。
    const int timed = outer || tm;
    const uint64_t t0 = timed ? now_ns() : 0;
    for (;;) {
        nvn_plat_safepoint();   // 一次提交可连续回放数秒：让平台的停世界事务在命令之间越过本线程（nvn_plat.h）
        op_hdr h; memcpy(&h, p, sizeof h);
        if (rec_bad(h)) { nvn_unimpl("rec", "bad_record", p); break; }   // 按这条列表的 END 处理：走下面唯一的出口
        uint64_t t_cmd = tm ? now_ns() : 0;
        const void *a = p + 8;
        switch (h.op) {
            case OP_END: goto out;   // 唯一出口：帧级账在那边按「是否最外层」累加一次
            case OP_JUMP: { const uint8_t *t; memcpy(&t, a, 8); p = t; continue; }
            case OP_CALL: { uint64_t t; memcpy(&t, a, 8);
                if (g_ret_n >= 64) { nvn_unimpl("rec", "call_depth_over_64", p); break; }
                {   // #768338 安全阀（同 nvn_mtl.m OP_CALL，判据在 hle_nvn.c nvn_cmd_call_target）：目标落在命令记录区却不是任何录制的句柄
                    //   （它的录制被覆盖、块已被别的录制复用）→ 记红、跳过这次调用，不执行不相干的内容；还在隔离区的旧录制照常执行
                    uint64_t to; int ck = nvn_cmd_call_resolve(t, &to); if (ck == 2) { t = to; ck = 0; }   // 同一设备地址上有新录制：跳到它（同真机，#768338 根修）
                    if (ck < 0) { static unsigned n; if (n++ < 8) { char m[200]; snprintf(m, sizeof m, "command-list call into reused host blocks: target %#llx is no recording's handle, call skipped (depth %d)", (unsigned long long)t, g_ret_n);
                        nvn_plat_log(NVN_PLAT_LOG_RED, "replay", m); } break; }
                }
                if (g_ret_n < 16) g_ret_stk[g_ret_n] = p + h.size;   // 环判：各层 CALL 之后余下的命令
                g_ret_n++; uint64_t sub = exec_list((const uint8_t *)(uintptr_t)t); g_ret_n--;
                if (g_xq_unwind) { xq_unwind_push(p + h.size); goto out; }   // 子列表里停住了：本层从 CALL 之后接着回放
                // 逐命令账：OP_CALL 只记这个记录自身的递归开销（取参数、压 / 弹一层），子列表里每条命令已经在子层各自记过；
                // 记整段会把同一批命令算两遍（与帧级账那条是同一个毛病的两半）。t_cmd 在子列表开始前取、now 在它返回后取，
                // 单调钟下 now - t_cmd 一定大于 sub，不会回绕。
                if (tm) { uint64_t dns = now_ns() - t_cmd - sub;
                    pf_add(RP_PERF_EXEC_OTHER_NS, dns); if (h.op < 64) __atomic_fetch_add(&g_op_ns[h.op], dns, __ATOMIC_RELAXED); }
                break; }
            case OP_SIGNAL_EVENT: { volatile uint32_t *val; uint32_t m, v; memcpy(&val, a, 8); memcpy(&m, (const uint8_t *)a + 8, 4); memcpy(&v, (const uint8_t *)a + 12, 4);
                if (m & NVN_EV_WAIT) {   // GPU 侧等事件：等的信号还没回放（别的队列后面的提交）→ 停住这条队列，续点从等待之后开始（跨队列段）
                    if (ev_wait(val, m & ~NVN_EV_WAIT, v, p + h.size)) { xq_unwind_push(p + h.size); goto out; }
                }
                else post_event(val, m, v);
                break; }
            case OP_REPORT_COUNTER: { uint64_t t, ad; memcpy(&t, a, 8); memcpy(&ad, (const uint8_t *)a + 8, 8);
                if (s2a_nvn_render_cond()) rc_note(ad, t == NVN_COUNTER_TYPE_TIMESTAMP || t == NVN_COUNTER_TYPE_TIMESTAMP_TOP);
                if (t == NVN_COUNTER_TYPE_SAMPLES_PASSED) occ_report(g_cmd, ad);
                else post_report(ad, (uint32_t)t);
                break; }
            case OP_RESET_COUNTER: { uint64_t t; memcpy(&t, a, 8); if (t == NVN_COUNTER_TYPE_SAMPLES_PASSED) occ_reset(g_cmd); break; }   // 其余计数器的报告值本来就写 0，复位无事可做
            case OP_RENDER_COND: rc_cond(a); break;
            case OP_DRAW: { if (g_rc_skip) break; p_draw t; rp_draw(g_cmd, draw_rec(a, h.size, &t), NULL, p); break; }
            case OP_DRAW_IDX: { if (g_rc_skip) break; p_draw_idx t; rp_draw(g_cmd, NULL, draw_idx_rec(a, h.size, &t), p); break; }
            case OP_MULTI_DRAW: { if (g_rc_skip) break; p_multi_draw m; if (h.size - 8 < sizeof m) { nvn_unimpl("rec", "multi_draw_short", p); break; } memcpy(&m, a, sizeof m); rp_multi_draw(g_cmd, &m, p); break; }
            case OP_SET_RT: { p_set_rt t; rp_pass_set_rt(g_cmd, set_rt_rec(a, h.size, &t)); sub_split(); break; }
            case OP_CLEAR_COLOR: if (!g_rc_skip) rp_pass_clear_color(g_cmd, a, p); break;
            case OP_CLEAR_DS: if (!g_rc_skip) rp_pass_clear_ds(g_cmd, a, p); break;
            case OP_BARRIER: { int32_t bits; memcpy(&bits, a, 4); rp_pass_barrier((uint32_t)bits); break; }
            case OP_COPY_T2B: rp_pass_flush(g_cmd); rp_op_copy_t2b(g_cmd, a, p); break;
            case OP_CLEAR_TEX: rp_pass_flush(g_cmd); rp_op_clear_tex(g_cmd, a, p); break;
            case OP_COPY_B2T: rp_pass_flush(g_cmd); rp_op_copy_b2t(g_cmd, a, p); break;   // 传输在通道外
            case OP_COPY_T2T: rp_pass_flush(g_cmd); rp_op_copy_t2t(g_cmd, a, p); break;   // 先落地待折清除：拷贝可能读写那些目标
            case OP_UPDATE_UB: rp_op_update_ub(a, p); break;
            case OP_COPY_B2B: rp_op_copy_b2b(a, p); break;
            case OP_CLEAR_BUF: rp_op_clear_buf(a, p); break;
            case OP_WAIT_SYNC: {
                const sync_t *s; void *ev; uint64_t v;
                memcpy(&s, a, sizeof s);
                if (!s || !sync_published(s, NULL)) nvn_unimpl("sync", "wait_sync_unpublished", p);
                else if (sync_ext(s, &ev, &v)) nvn_unimpl("sync", "wait_sync_external", p);
                // 已发布的 NVN 栅栏在同一后端队列上，之前的工作按提交顺序执行；无需 CPU 等待。
                break;
            }
            case OP_FENCE_SYNC: { sync_t *s; memcpy(&s, a, 8); if (s) sync_publish(s, g_fence + SUB_STEP); break; }   // 本次提交主段的栅栏值
            case OP_DISPATCH: {
                const p_dispatch *dp = a; static int said;   // 调试开关 nvk_drawlog：头几次把它的输入列出来
                if (said < 6 && nvn_plat_flag("nvk_drawlog", 0)) { said++; char b[700]; int o = snprintf(b, sizeof b, "计算派发 %dx%dx%d 间接 %#llx 着色器键 %02x%02x%02x%02x 有效 %d；", dp->x, dp->y, dp->z, (unsigned long long)dp->ind,
                        rp_S.skey[5][0], rp_S.skey[5][1], rp_S.skey[5][2], rp_S.skey[5][3], rp_S.skey_ok >> 5 & 1);
                    for (int i = 0; i < 16; i++) if (rp_S.ubo[5][i].addr) o += snprintf(b + o, sizeof b - (size_t)o, " 常量%d(%llu)", i, (unsigned long long)rp_S.ubo[5][i].size);
                    for (int i = 0; i < 16; i++) if (rp_S.ssbo[5][i].addr) o += snprintf(b + o, sizeof b - (size_t)o, " 存储%d(%llu)", i, (unsigned long long)rp_S.ssbo[5][i].size);
                    for (int i = 0; i < 32; i++) if (rp_S.img[5][i]) o += snprintf(b + o, sizeof b - (size_t)o, " 图像%d(#%llu)", i, (unsigned long long)(rp_S.img[5][i] & 0xFFFFF));
                    for (int i = 0; i < 32; i++) if (rp_S.tex[5][i]) o += snprintf(b + o, sizeof b - (size_t)o, " 贴图%d(#%llu)", i, (unsigned long long)(rp_S.tex[5][i] & 0xFFFFF));
                    nvn_plat_log(NVN_PLAT_LOG_INFO, "dispatch", b); }
                rp_dispatch(g_cmd, dp, p);
                break; }
            default:
                if (!rp_state_op(h.op, a, h.size)) nvn_unimpl("op", rp_op_name(h.op), p);
                break;
        }
        if (h.op == OP_DRAW || h.op == OP_DRAW_IDX) __atomic_fetch_add(&g_fr_draws, 1, __ATOMIC_RELAXED);   // 帧级账：这一帧画了多少笔
        // OP_CALL 不在这里记：它只记递归自身的开销（见上面的 case），子列表各自记过
        if (tm && h.op != OP_CALL) {
            uint64_t dns = now_ns() - t_cmd;
            if (h.op == OP_DRAW || h.op == OP_DRAW_IDX) pf_add(RP_PERF_EXEC_DRAW_NS, dns); else { pf_add(RP_PERF_EXEC_OTHER_NS, dns); if (h.op < 64) __atomic_fetch_add(&g_op_ns[h.op], dns, __ATOMIC_RELAXED); }
        }
        p += h.size;
    }
out:
    {
        const uint64_t t1 = timed ? now_ns() : 0;
        // 帧级账只由最外层累加一次：里层的时间已经包括在外层的墙钟里，再记一层就是重复统计。
        if (outer) __atomic_fetch_add(&g_fr_exec_ns, t1 - t0, __ATOMIC_RELAXED);
        return tm ? t1 - t0 : 0;   // 子列表耗时交给父层的 OP_CALL 账
    }
}

// 前端（hle_nvn.c → nvn_be_submit）的唯一入口：每次提交的每条命令列表调一次，g_ret_n 为 0，也就是「最外层」。
void nvn_be_exec(const uint8_t *p) { (void)exec_list(p); }

// ---------- 跨队列事件顺序（照 graphics/nvn/gfx/nvn/nvn_xqueue.inc 移到 Vulkan 回放；开关 debug.s2a.nvk_xq，缺省 1） ----------
// 游戏的几条 NVN 队列并行跑：一条用 WaitEvent 排在别的队列的 SignalEvent 之后，而那笔信号可能在之后的提交里才交上来。本层把所有队列按游戏的提交顺序
// 回放进同一条 Vulkan 队列：等的信号还没回放时，原地放行就是让等待方跑到它所等的工作前面（读到上一帧 / 还没写好的数据）。
// 11-26 SM-A9080：道具、角色每局随机错贴图 / 黑影，地面过渡生硬；28b 之后日志里唯一未接的就是 OP_SIGNAL_EVENT+WAIT。
// 做法同 iOS：这样的等待停住这条队列——已回放的部分照常交段，余下的命令流（最里层的续点在前，然后各层 CALL 之后，然后本次提交余下的句柄）和回放状态
//（rp_S、rp_R、逻辑目标、条件渲染的时间戳表）按队列留着，这条队列之后的提交排在后面。每次提交结束，等待已满足的停住队列按序接着回放（各成一段），直到没有可放的。
// 保险：会成环的停靠（停住的队列发这条在等的信号、又等这条之后才发的信号）当场放行并报红；停在 256 次提交之后，或 CPU 要它的结果（SyncWait 欠着的栅栏、
// QueueFinish、在它上面上屏）时强制放行。停住期间在这条队列上取的栅栏（QueueFenceSync）欠着，接着回放那段提交时以它的栅栏发布。
typedef struct { struct rp_state s; struct rp_target r; struct rp_pass_rt_saved pass; int rc_skip; uint32_t nrc; uint64_t rc[]; } xq_state;
typedef struct {
    void *q;                          // NVN 队列（这里不透明）
    uint64_t *cont; int ncont, ccap;  // 还要回放的命令流，按序（各自回放到自己的 OP_END）
    xq_state *state;                  // 停住那一刻的回放状态
    int parked;                       // 1 = 等 (val, mode, v)；2 = 等 dep 队列停住的工作放完（QueueWaitSync 等它欠着的栅栏）；0 = 可跑
    volatile uint32_t *val; uint32_t mode, v; void *dep;
    uint64_t since;                   // 停住时的 g_xq_subs
    sync_t **owed; int nowed, ocap;   // 停住期间在这条队列上取的栅栏
    volatile uint32_t *sig[64]; int nsig, sigall;   // 停住的命令流里 GPU 侧发的事件（sigall：装不下，按「什么都发」算）——环判读这里
} xq_t;
static xq_t g_xq[XQ_MAX]; static int g_nxq;
static void *g_xq_cur;                                    // 正在回放的队列（只有 nvn_be_submit 这条路会停）
static const uint64_t *g_xq_ph; static int g_xq_pi, g_xq_pn;   // 本段的句柄表与当前下标（环判要看本段余下的句柄）
static uint64_t g_xq_subs, g_xq_parks, g_xq_resumes, g_xq_busy, g_xq_cycles, g_xq_forced, g_xq_owed_n, g_xq_deps, g_xq_pieces;
static pthread_mutex_t g_xq_mu = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t g_xq_cv = PTHREAD_COND_INITIALIZER;   // 欠着的栅栏：hle SyncWait 线程读
static int xq_on(void) { static int v = -1; static unsigned k; if (v < 0 || !(++k & 255)) v = nvn_plat_flag("nvk_xq", 1) != 0; return v; }

static xq_t *xq_find(void *q) { for (int i = 0; i < g_nxq; i++) if (g_xq[i].q == q) return &g_xq[i]; return NULL; }
static int xq_busy_q(void *q) { xq_t *e = xq_find(q); return e && (e->ncont || e->parked); }
static void xq_drop(xq_t *e) { pthread_mutex_lock(&g_xq_mu); free(e->cont); free(e->state); free(e->owed); *e = g_xq[--g_nxq]; pthread_mutex_unlock(&g_xq_mu); }
static xq_t *xq_new(void *q) {
    if (g_nxq == XQ_MAX) return NULL;
    pthread_mutex_lock(&g_xq_mu); xq_t *e = &g_xq[g_nxq++]; memset(e, 0, sizeof *e); e->q = q; pthread_mutex_unlock(&g_xq_mu); return e;
}
// 从 p 起的命令流（到它的 END，穿过 CALL / JUMP）在 GPU 侧发不发 val
static int xq_signals(const uint8_t *p, volatile uint32_t *val, int depth) {
    for (int steps = 0; p && steps < 1000000; steps++) {
        op_hdr h; memcpy(&h, p, sizeof h); if (rec_bad(h)) return 0;
        const uint8_t *a = p + 8;
        switch (h.op) {
            case OP_END: return 0;
            case OP_JUMP: memcpy(&p, a, 8); continue;
            case OP_CALL: { const uint8_t *t; memcpy(&t, a, 8); if (depth < 8 && xq_signals(t, val, depth + 1)) return 1; break; }
            case OP_SIGNAL_EVENT: { volatile uint32_t *x; uint32_t m; memcpy(&x, a, 8); memcpy(&m, a + 8, 4); if (x == val && !(m & NVN_EV_WAIT)) return 1; break; }
            default: break;
        }
        p += h.size;
    }
    return 0;
}
static void xq_sig_walk(xq_t *e, const uint8_t *p, int depth) {
    for (int steps = 0; p && steps < 1000000 && !e->sigall; steps++) {
        op_hdr h; memcpy(&h, p, sizeof h); if (rec_bad(h)) return;
        const uint8_t *a = p + 8;
        if (h.op == OP_END) return;
        if (h.op == OP_JUMP) { memcpy(&p, a, 8); continue; }
        if (h.op == OP_CALL) { const uint8_t *t; memcpy(&t, a, 8); if (depth < 8) xq_sig_walk(e, t, depth + 1); else e->sigall = 1; }
        if (h.op == OP_SIGNAL_EVENT) { volatile uint32_t *x; uint32_t m; memcpy(&x, a, 8); memcpy(&m, a + 8, 4);
            if (!(m & NVN_EV_WAIT)) { int k = 0; while (k < e->nsig && e->sig[k] != x) k++; if (k == e->nsig) { if (e->nsig == 64) e->sigall = 1; else e->sig[e->nsig++] = x; } } }
        p += h.size;
    }
}
static int xq_sig_has(const xq_t *e, volatile uint32_t *val) { if (e->sigall) return 1; for (int k = 0; k < e->nsig; k++) if (e->sig[k] == val) return 1; return 0; }
static int xq_push(xq_t *e, uint64_t h) {
    if (e->ncont == e->ccap) { int c = e->ccap ? e->ccap * 2 : 16; uint64_t *n = realloc(e->cont, sizeof *n * (size_t)c); if (!n) return 0; e->cont = n; e->ccap = c; }
    e->cont[e->ncont++] = h; xq_sig_walk(e, (const uint8_t *)(uintptr_t)h, 0); return 1;
}
static xq_state *xq_state_save(void) {
    uint32_t k = g_rc_npend; xq_state *x = calloc(1, sizeof *x + (size_t)k * sizeof(uint64_t)); if (!x) return NULL;
    x->s = rp_S; x->r = rp_R; rp_pass_rt_save(&x->pass); x->rc_skip = g_rc_skip; x->nrc = k; if (k) memcpy(x->rc, g_rc_pend, (size_t)k * sizeof(uint64_t));
    return x;
}
static void xq_state_load(const xq_state *x) {
    rp_S = x->s; rp_R = x->r; rp_pass_rt_load(g_cmd, &x->pass); g_rc_skip = x->rc_skip;
    for (uint32_t i = 0; i < x->nrc; i++) rc_note(x->rc[i], 1);
    rp_dirty_all(); for (int i = 0; i < 6; i++) rp_tex_sep_gen[i]++;   // 分离贴图槽整份换了（同 rp_state_reset）
}
// 这个没满足的等待能不能停住当前队列。next = 等待之后的那条命令
static int xq_may_park(const uint8_t *next, volatile uint32_t *val) {
    if (!g_xq_cur || !xq_on()) return 0;
    if (g_ret_n > XQ_UNWIND_MAX - 2) { g_xq_busy++; return 0; }
    for (int i = 0; i < g_nxq; i++) {   // 环：停住的队列发这条在等的信号，又在等这条之后才发的信号
        const xq_t *e = &g_xq[i];
        if (e->q == g_xq_cur || e->parked != 1 || !xq_sig_has(e, val) || ev_cond(ev_now(e->val), e->mode, e->v)) continue;
        int mine = xq_signals(next, e->val, 0);
        for (int k = g_xq_pi + 1; !mine && g_xq_ph && k < g_xq_pn; k++) mine = xq_signals((const uint8_t *)(uintptr_t)g_xq_ph[k], e->val, 0);
        for (int k = g_ret_n - 1; !mine && k >= 0 && k < 16; k--) mine = xq_signals(g_ret_stk[k], e->val, 0);
        if (mine) { g_xq_cycles++; static int n; if (n++ < 4) { char m[220]; snprintf(m, sizeof m, "跨队列等事件 %p：队列 %p 停着等 %p，而那只由本队列之后才发、又发本队列在等的：成环，当场放行", (void *)val, e->q, (void *)e->val); nvn_plat_log(NVN_PLAT_LOG_RED, "replay", m); } return 0; }
    }
    return 1;
}
static void xq_publish_owed(xq_t *e, uint64_t fence) {
    if (!e->nowed) return;
    pthread_mutex_lock(&g_xq_mu); for (int i = 0; i < e->nowed; i++) sync_publish(e->owed[i], fence); e->nowed = 0; pthread_cond_broadcast(&g_xq_cv); pthread_mutex_unlock(&g_xq_mu);
}
// 一段：把队列 q 的命令流 h[0..n) 当一次提交回放；停住返回 1（余下的进 q 的表项）
static int xq_piece(void *q, const uint64_t *h, int n, xq_state *state) {
    __atomic_fetch_add(&g_fr_subs, 1, __ATOMIC_RELAXED);
    nvn_hle_queue_enter(q);
    uint64_t t0 = now_ns();
    nvn_be_sub_begin(); nvn_hle_piece_begun(); if (state) xq_state_load(state);
    uint64_t t1 = now_ns();
    nvn_be_sub_index(h, n);
    g_xq_cur = xq_on() ? q : NULL; g_xq_unwind = 0; g_xq_nuc = 0; g_xq_ucover = 0; g_xq_ph = h; g_xq_pn = n;
    int i = 0;
    for (; i < n; i++) { g_xq_pi = i; nvn_be_exec_rest(h + i + 1, n - i - 1); nvn_be_exec((const uint8_t *)(uintptr_t)h[i]); if (g_xq_unwind) break; }
    nvn_be_exec_rest(NULL, 0); g_xq_cur = NULL; g_xq_ph = NULL;
    uint64_t t2 = now_ns();
    xq_state *st = g_xq_unwind ? xq_state_save() : NULL;
    uint64_t fence = nvn_be_sub_commit();
    uint64_t t3 = now_ns();
    pf_add(RP_PERF_SUB_PRE_NS, t1 - t0); pf_add(RP_PERF_SUB_EXEC_NS, t2 - t1); pf_add(RP_PERF_SUB_POST_NS, t3 - t2); pf_add(RP_PERF_SUBMIT_NS, t3 - t0);
    xq_t *e = xq_find(q);
    if (!g_xq_unwind) { if (e) { xq_publish_owed(e, fence); if (!e->ncont && !e->parked) xq_drop(e); } return 0; }
    g_xq_unwind = 0;
    // 停不住（续点超深 / 存不下状态 / 队列表满）：续点照样要回放——状态还没被别的队列动过，马上接着回放（同改前的放行）
    if (g_xq_ucover || !st || (!e && !(e = xq_new(q)))) {
        static int nr; if (nr++ < 4) nvn_plat_log(NVN_PLAT_LOG_RED, "replay", g_xq_ucover ? "跨队列停靠：CALL 嵌套过深，续点放不下，当场放行" : "跨队列停靠：状态 / 队列表放不下，当场放行");
        free(st); g_xq_forced++;
        uint64_t *c = malloc(sizeof *c * (size_t)(g_xq_nuc + n)); int nc = 0;
        if (c) { for (int k = 0; k < g_xq_nuc; k++) c[nc++] = (uint64_t)(uintptr_t)g_xq_uc[k]; for (int k = i + 1; k < n; k++) c[nc++] = h[k]; }
        if (c && nc) xq_piece(q, c, nc, NULL);
        free(c); return 0;
    }
    uint64_t *rest = e->cont; int nrest = e->ncont; e->cont = NULL; e->ncont = e->ccap = 0; e->nsig = e->sigall = 0;   // 排在后面的（第一次停住时没有）
    int ok = 1;
    for (int k = 0; ok && k < g_xq_nuc; k++) ok = xq_push(e, (uint64_t)(uintptr_t)g_xq_uc[k]);
    for (int k = i + 1; ok && k < n; k++) ok = xq_push(e, h[k]);
    for (int k = 0; ok && k < nrest; k++) ok = xq_push(e, rest[k]);
    free(rest);
    if (!ok) nvn_plat_log(NVN_PLAT_LOG_RED, "replay", "跨队列停靠：续点表扩不了，后面的命令流丢了");
    free(e->state); e->state = st;
    e->parked = 1; e->val = g_xq_pval; e->mode = g_xq_pmode; e->v = g_xq_pv; e->since = g_xq_subs; g_xq_parks++;
    { static int n_; if (!n_++) { char m[240]; snprintf(m, sizeof m, "跨队列等事件：队列 %p 停在等 %p（方式 %u、值 %u、现 %u）上，等别的队列的信号回放后接着回放（首例）", q, (void *)g_xq_pval, g_xq_pmode, g_xq_pv, ev_now(g_xq_pval)); nvn_plat_log(NVN_PLAT_LOG_INFO, "replay", m); } }
    return 1;
}
static int xq_ready(const xq_t *e) {
    if (e->parked == 1) return ev_cond(ev_now(e->val), e->mode, e->v);
    if (e->parked == 2) return !xq_busy_q(e->dep);
    return e->ncont > 0;
}
// 放一条队列停住的工作（可能又停住）；force = 等待没满足就放
static void xq_run(xq_t *e, int force) {
    void *q = e->q; uint64_t *c = e->cont; int nc = e->ncont; xq_state *st = e->state;
    e->cont = NULL; e->ncont = e->ccap = 0; e->state = NULL; e->parked = 0; e->nsig = e->sigall = 0;
    if (force) g_xq_forced++; else g_xq_resumes++;
    if (nc) { g_xq_pieces++; xq_piece(q, c, nc, st); }
    else if ((e = xq_find(q)) && !e->parked) { xq_publish_owed(e, nvn_be_last_fence()); xq_drop(e); }
    free(c); free(st);
}
static void xq_drain_ready(void) {
    for (int again = 1; again;) { again = 0;
        for (int i = 0; i < g_nxq; i++) if (xq_ready(&g_xq[i])) { xq_run(&g_xq[i], 0); again = 1; break; } }
}
static void xq_stats(void) {
    if (g_xq_subs % 3000 || !(g_xq_parks | g_xq_busy | g_xq_cycles | g_xq_forced)) return;
    char m[400]; snprintf(m, sizeof m, "跨队列等事件到第 %llu 次提交：停住 %llu、接着回放 %llu、嵌套过深不停 %llu、成环 %llu、强制放行 %llu、欠着的栅栏 %llu、排在停住队列后面的队列等待 %llu、现停着 %d、多出的段 %llu",
        (unsigned long long)g_xq_subs, (unsigned long long)g_xq_parks, (unsigned long long)g_xq_resumes, (unsigned long long)g_xq_busy, (unsigned long long)g_xq_cycles, (unsigned long long)g_xq_forced,
        (unsigned long long)g_xq_owed_n, (unsigned long long)g_xq_deps, g_nxq, (unsigned long long)g_xq_pieces);
    nvn_plat_log(NVN_PLAT_LOG_INFO, "replay", m);
}
// CPU 要它的结果（或看门狗）：现在放。调用方持提交锁
static void xq_force(xq_t *e, const char *why) {
    static int n; if (n++ < 8) { char m[260]; snprintf(m, sizeof m, "【红】跨队列等事件：队列 %p 没等到（%p，值 %u，现 %u）就放行：%s", e->q, (void *)e->val, e->v, e->val ? ev_now(e->val) : 0, why); nvn_plat_log(NVN_PLAT_LOG_INFO, "replay", m); }
    xq_run(e, 1); xq_drain_ready();
}
// 一次 NVN 队列提交（hle_nvn.c nvnQueueSubmitCommands，持提交锁）
void nvn_be_submit(void *q, const uint64_t *h, int n) {
    g_xq_subs++;
    xq_t *e = xq_find(q);
    if (e && (e->ncont || e->parked)) { for (int i = 0; i < n; i++) if (!xq_push(e, h[i])) { nvn_plat_log(NVN_PLAT_LOG_RED, "replay", "跨队列停靠：续点表扩不了，强制放行"); xq_force(e, "out of memory"); xq_piece(q, h + i, n - i, NULL); break; } }   // 排在它停住的工作后面，按序
    else xq_piece(q, h, n, NULL);
    xq_drain_ready();
    for (int i = 0; i < g_nxq; i++) if (g_xq[i].parked && g_xq_subs - g_xq[i].since > XQ_WATCHDOG) { xq_force(&g_xq[i], "停了 256 次提交还没等到"); i = -1; }
    xq_stats();
}
// QueueFinish / 在 q 上上屏：它停住的工作现在放
void nvn_be_xq_flush(void *q, const char *why) { xq_t *e = xq_find(q); if (e && (e->ncont || e->parked)) xq_force(e, why); }
// QueueFenceSync：q 有停住的工作 → 1，这个栅栏欠着（那部分回放时发布）
int nvn_be_xq_fence(void *q, void *sv) {
    sync_t *s = sv; xq_t *e = xq_find(q); if (!e || !(e->ncont || e->parked)) return 0;
    pthread_mutex_lock(&g_xq_mu);
    if (e->nowed == e->ocap) { int c = e->ocap ? e->ocap * 2 : 8; sync_t **o = realloc(e->owed, sizeof *o * (size_t)c); if (!o) { pthread_mutex_unlock(&g_xq_mu); xq_force(e, "欠着的栅栏表扩不了"); return 0; } e->owed = o; e->ocap = c; }
    s->fenced = 0; s->ext_ev = NULL; e->owed[e->nowed++] = s; pthread_mutex_unlock(&g_xq_mu); g_xq_owed_n++;
    return 1;
}
static int xq_owed_locked(const void *s, void **q) { for (int i = 0; i < g_nxq; i++) for (int k = 0; k < g_xq[i].nowed; k++) if ((const void *)g_xq[i].owed[k] == s) { if (q) *q = g_xq[i].q; return 1; } return 0; }
int nvn_be_xq_owed(const void *s, void **q) { pthread_mutex_lock(&g_xq_mu); int r = xq_owed_locked(s, q); pthread_mutex_unlock(&g_xq_mu); return r; }
// SyncWait 等一个欠着的栅栏：最多 ns 纳秒等它发布；1 = 已发布
int nvn_be_xq_owed_wait(const void *s, uint64_t ns) {
    struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts); uint64_t t = (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec + ns; ts.tv_sec = (time_t)(t / 1000000000ull); ts.tv_nsec = (long)(t % 1000000000ull);
    pthread_mutex_lock(&g_xq_mu); int r = 0;
    while ((r = !xq_owed_locked(s, NULL)) == 0) if (pthread_cond_timedwait(&g_xq_cv, &g_xq_mu, &ts)) { r = !xq_owed_locked(s, NULL); break; }
    pthread_mutex_unlock(&g_xq_mu); return r;
}
// QueueWaitSync(q, s)，s 欠在 owner 上：q 之后的提交排在 owner 停住的工作后面
void nvn_be_xq_wait_queue(void *q, void *owner) {
    if (q == owner || !xq_busy_q(owner)) return;
    xq_t *e = xq_find(q);
    if (e && (e->ncont || e->parked)) return;
    if (!e && !(e = xq_new(q))) return;
    e->parked = 2; e->dep = owner; e->since = g_xq_subs; g_xq_deps++;
}
