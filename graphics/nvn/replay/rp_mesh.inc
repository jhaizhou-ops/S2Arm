// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// Switch 2 的任务 / 网格绘制（图元号 0x40，rp_draw.c 内联）。移动 GPU 没有网格着色器：两段都编成计算着色器，输出写进这一笔自己的交换缓冲，
//   再用一段取数顶点阶段把它当普通的带索引间接绘制画出来（版式与各步见 direct/spirv_mesh_xo.h，做法同 nvn_geometry.inc 的 mesh_tasks_draw）：
//     任务阶段 → 排表（各任务组要几个网格组）→ 网格阶段 → 展开索引 → 光栅
//   全部派发在通道外，所以每笔会先收一次通道。网格组数只有 GPU 知道：交换缓冲按上几帧同一对程序见过的最大组数留余量开，装不下的组不画并记账。
enum { MX_PAIRS = 256, MX_RING = 32, MX_SLOT = 128, MX_FIRST_MESH = 256, MX_FIRST_TASK = 256, MX_WORKERS = 2 };   // 一条大的编译要 0.7–1 GB 内存
#define MX_CHUNK (16ull << 20)
enum { MX_POOL = 32, MX_SPARE = 8 };   // 等 GPU 用完再用的块最多记多少；已经用完的最多留多少
#define MX_WINDOW_NS 5000000000ull
struct mx_pair { uint32_t at, back, mesh, task, mesh0, task0; uint64_t t0; };   // at：读回区的第几格；mesh / task：这一窗（MX_WINDOW_NS）见过的最大组数，mesh0 / task0：上一窗的
static struct {
    nvn_gpu_pipe sched, expand; int bad;
    nvn_gpu_buf chunk; uint64_t used, size; int down;   // 交换缓冲从整块里切；用满就换一块
    struct { nvn_gpu_buf b; uint64_t fence; } old[MX_POOL]; uint32_t nold;   // 换下来的块，先换的在前：GPU 做完 fence 就能再用
    nvn_gpu_buf back; uint32_t npair; nvn_hmap pairs;
    uint64_t draws, bytes, cut, trunc, guard, wait;
} g_mxr = {.pairs = {.klen = 16}};
struct mx_row { uint8_t key[8], ok; p_bind_buf ubo[16], ssbo[16]; uint64_t tex[RP_NTEX], samp[128], img[32]; uint8_t bound[128];
                uint8_t push[NVN2_PUSH_SLOTS][NVN2_PUSH_BYTES]; uint64_t push_ver[NVN2_PUSH_SLOTS], sep, vt, vs, vu, vb, vi; };

// ---- 管线放后台建 ----
// 网格阶段的程序又大又缺寄存器，一条能编十几秒（真机：一个场景 10 条共 100 多秒），一进场景就缺一批。当场建会把整局卡住：
//   交后台线程，建好之前这一笔先不画。建成的在后端缓存里，回放线程再取就是命中；建失败的回到当场建拿真实错误
void nvn_gpu_cpipe_prepare_dirty(nvn_gpu_pipe p) __attribute__((weak));   // 同 rp_peek.inc
struct mx_job { struct mx_job *next; rp_pfail_k key; int state; int gfx; nvn_gpu_stage_desc cs; nvn_gpu_pipe_desc pd; };   // state：0 在建、1 好了、2 失败
static struct {
    pthread_mutex_t mu; pthread_cond_t cv; pthread_t th[MX_WORKERS]; int nth, stop;
    struct mx_job *head, *tail; nvn_hmap jobs; uint32_t queued, done; uint64_t t0;
} g_mxw = {.mu = PTHREAD_MUTEX_INITIALIZER, .cv = PTHREAD_COND_INITIALIZER, .jobs = {.klen = sizeof(rp_pfail_k)}};
int s2a_android_set_thread_nice(int nice_value) __attribute__((weak));
int nvn_gpu_vk_pipe_cache_kick(void) __attribute__((weak));
static void *mx_worker(void *u) {   // [后台]
    (void)u;
    if (s2a_android_set_thread_nice) s2a_android_set_thread_nice(5);   // 让着提交线程和取库线程
    pthread_mutex_lock(&g_mxw.mu);
    for (;;) {
        while (!g_mxw.stop && !g_mxw.head) pthread_cond_wait(&g_mxw.cv, &g_mxw.mu);
        if (g_mxw.stop) break;
        struct mx_job *const j = g_mxw.head;
        if (!(g_mxw.head = j->next)) g_mxw.tail = NULL;
        pthread_mutex_unlock(&g_mxw.mu);
        nvn_gpu_err err = {0}; nvn_gpu_pipe p = NULL; const uint64_t t0 = rp_fu_now();
        const nvn_gpu_rc rc = j->gfx ? nvn_gpu_pipe_get(&j->pd, NVN_GPU_PIPE_SYNC, &p, &err) : nvn_gpu_cpipe_get(&j->cs, NVN_GPU_PIPE_SYNC, &p, &err);
        if (!j->gfx && nvn_gpu_ok(rc) && p && nvn_gpu_cpipe_prepare_dirty) nvn_gpu_cpipe_prepare_dirty(p);
        __atomic_store_n(&j->state, nvn_gpu_ok(rc) && p ? 1 : 2, __ATOMIC_RELEASE);
        const uint64_t took = rp_fu_now() - t0;
        if (took > 1000000000ull) {   // 真编了一条：马上写进驱动缓存，这时退出也不用重来
            const int saved = nvn_gpu_vk_pipe_cache_kick ? nvn_gpu_vk_pipe_cache_kick() : 0;
            char b[120]; snprintf(b, sizeof b, "网格绘制的管线：一条%s编了 %.1f 秒%s", j->gfx ? "光栅" : "计算", (double)took / 1e9, saved ? "，已存" : "");
            nvn_plat_log(NVN_PLAT_LOG_INFO, "replay", b);
        }
        pthread_mutex_lock(&g_mxw.mu);
        if (++g_mxw.done == g_mxw.queued) {
            char b[120]; snprintf(b, sizeof b, "网格绘制的管线：后台建完 %u 条，这一批用了 %.1f 秒", g_mxw.done, (double)(rp_fu_now() - g_mxw.t0) / 1e9);
            nvn_plat_log(NVN_PLAT_LOG_INFO, "replay", b);
        }
    }
    pthread_mutex_unlock(&g_mxw.mu);
    return NULL;
}
static void mx_workers_stop(void) {   // 着色器随后就放：先等在建的收尾
    pthread_mutex_lock(&g_mxw.mu); g_mxw.stop = 1; pthread_cond_broadcast(&g_mxw.cv); pthread_mutex_unlock(&g_mxw.mu);
    for (int i = 0; i < g_mxw.nth; i++) pthread_join(g_mxw.th[i], NULL);
    nvn_hm_clear(&g_mxw.jobs, free); free(g_mxw.jobs.slots); nvn_hm_init(&g_mxw.jobs, sizeof(rp_pfail_k));
    g_mxw.nth = g_mxw.stop = 0; g_mxw.head = g_mxw.tail = NULL; g_mxw.queued = g_mxw.done = 0;
}
// 0 在建、1 好了、2 失败（或者没有后台可用：当场建）
static int mx_job_state(const nvn_gpu_shader cs, const nvn_gpu_pipe_desc *pd) {
    static int on = -1; if (on < 0) on = nvn_plat_flag("nvk_mesh_async", 1) != 0;
    if (!on) return 2;
    rp_pfail_k key; memset(&key, 0, sizeof key);
    if (pd) key = rp_pfail_key(pd); else memcpy(&key, &cs, sizeof cs);
    struct mx_job *j = nvn_hm_get(&g_mxw.jobs, &key);
    if (j) return __atomic_load_n(&j->state, __ATOMIC_ACQUIRE);
    while (g_mxw.nth < MX_WORKERS && !pthread_create(&g_mxw.th[g_mxw.nth], NULL, mx_worker, NULL)) {
#if defined(__linux__)
        pthread_setname_np(g_mxw.th[g_mxw.nth], "nvk-mesh-pipe");
#endif
        g_mxw.nth++;
    }
    if (!g_mxw.nth || !(j = calloc(1, sizeof *j))) return 2;
    j->key = key; j->gfx = pd != NULL; if (pd) j->pd = *pd; else j->cs.sh = cs;
    nvn_hm_put(&g_mxw.jobs, &key, j);
    pthread_mutex_lock(&g_mxw.mu);
    if (g_mxw.queued == g_mxw.done) g_mxw.t0 = rp_fu_now();
    if (g_mxw.tail) g_mxw.tail->next = j; else g_mxw.head = j;
    g_mxw.tail = j; g_mxw.queued++;
    pthread_cond_signal(&g_mxw.cv); pthread_mutex_unlock(&g_mxw.mu);
    return 0;
}
static nvn_gpu_rc mx_pipe(const nvn_gpu_pipe_desc *pd, nvn_gpu_pipe *out, nvn_gpu_err *err, int *skip_it) {
    if (nvn_gpu_pipe_lookup && nvn_gpu_pipe_lookup(pd, out)) return (nvn_gpu_rc){0};
    if (!mx_job_state(NULL, pd)) { *out = NULL; *skip_it = 1; g_mxr.wait++; return (nvn_gpu_rc){0}; }
    return rp_pipe_get_sync(pd, out, err);
}

static void mesh_reset(void) {   // 管线归后端缓存；缓冲是自己的
    mx_workers_stop();
    if (g_mxr.chunk) nvn_gpu_buf_release(g_mxr.chunk, NULL, NULL);
    for (uint32_t i = 0; i < g_mxr.nold; i++) nvn_gpu_buf_release(g_mxr.old[i].b, NULL, NULL);
    if (g_mxr.back) nvn_gpu_buf_release(g_mxr.back, NULL, NULL);
    nvn_hm_clear(&g_mxr.pairs, free); free(g_mxr.pairs.slots);
    memset(&g_mxr, 0, sizeof g_mxr); nvn_hm_init(&g_mxr.pairs, 16);
    memset(&g_mx, 0, sizeof g_mx); rp_mesh_raster = 0;
}
static nvn_gpu_pipe mx_cpipe(const uint32_t *spv, size_t bytes, int nent, uint32_t push, nvn_gpu_err *err) {
    nvn_gpu_layout_ent ent[2]; memset(ent, 0, sizeof ent);
    for (int i = 0; i < nent; i++) {
        ent[i].binding = (uint16_t)i; ent[i].cls = NVN_GPU_RES_SSBO; ent[i].count = 1; ent[i].stages = 1u << NVN_GPU_SH_CS;
        ent[i].access = i ? NVN_GPU_ACC_R : NVN_GPU_ACC_RW;
    }
    nvn_gpu_layout lay; memset(&lay, 0, sizeof lay); lay.ent = ent; lay.nent = (uint32_t)nent; lay.push_bytes = push;
    nvn_gpu_shader_src ss; memset(&ss, 0, sizeof ss);
    ss.stage = NVN_GPU_SH_CS; ss.kind = NVN_GPU_BLOB_SPIRV; ss.entry = "main"; ss.layout = &lay; ss.blob = spv; ss.bytes = bytes;
    nvn_gpu_stage_desc sd; memset(&sd, 0, sizeof sd); nvn_gpu_pipe p = NULL;
    if (!nvn_gpu_ok(nvn_gpu_shader_load(&ss, &sd.sh, err))) return NULL;
    if (!nvn_gpu_ok(nvn_gpu_cpipe_get(&sd, NVN_GPU_PIPE_SYNC, &p, err))) p = NULL;
    nvn_gpu_shader_release(sd.sh);
    return p;
}
static int mx_open(const void *rec) {
    if (g_mxr.expand) return 1;
    if (g_mxr.bad) return 0;
    nvn_gpu_err err = {0};
    g_mxr.sched = mx_cpipe(nvk_mesh_schedule_spv, sizeof nvk_mesh_schedule_spv, 2, sizeof(struct nvk_mesh_schedule_push), &err);
    if (g_mxr.sched && nvn_gpu_ok(nvn_gpu_buf_create(MX_PAIRS * MX_RING * MX_SLOT, NVN_GPU_MEM_SHARED, NULL, &g_mxr.back, &err)) &&
        g_mxr.back && nvn_gpu_buf_cpu(g_mxr.back)) {
        memset(nvn_gpu_buf_cpu(g_mxr.back), 0, MX_PAIRS * MX_RING * MX_SLOT);
        g_mxr.expand = mx_cpipe(nvk_mesh_expand_spv, sizeof nvk_mesh_expand_spv, 1, 0, &err);
    }
    if (g_mxr.expand) return 1;
    if (nvn_unimpl("draw", "mesh_helper_unavailable", rec) == 1 && err.why[0]) nvn_plat_log(NVN_PLAT_LOG_RED, "draw", err.why);
    g_mxr.bad = 1;
    return 0;
}
static nvn_gpu_buf mx_old_pop(void) {
    const nvn_gpu_buf b = g_mxr.old[0].b;
    memmove(g_mxr.old, g_mxr.old + 1, --g_mxr.nold * sizeof *g_mxr.old);
    return b;
}
// 换一块：手上这块记下本次提交的栅栏值，从 GPU 已经用完的旧块里取一块，没有才新建。
// 每帧要几十 MB，每次都新申请时系统要给每一页清零，占回放线程约两成。内容不用清：抬头整份写，各组的片由着色器自己先清零
static int mx_chunk_next(uint64_t size, nvn_gpu_err *err, nvn_gpu_rc *rc) {
    if (g_mxr.chunk) {
        if (g_mxr.size != MX_CHUNK) nvn_gpu_buf_release(g_mxr.chunk, NULL, NULL);
        else {
            if (g_mxr.nold == MX_POOL) nvn_gpu_buf_release(mx_old_pop(), NULL, NULL);
            g_mxr.old[g_mxr.nold].b = g_mxr.chunk; g_mxr.old[g_mxr.nold++].fence = rp_sub_fence();
        }
        g_mxr.chunk = NULL;
    }
    uint32_t done = 0;
    while (done < g_mxr.nold && rp_fence_done(g_mxr.old[done].fence)) done++;
    if (done && size == MX_CHUNK) { g_mxr.chunk = mx_old_pop(); done--; }
    for (; done > MX_SPARE; done--) nvn_gpu_buf_release(mx_old_pop(), NULL, NULL);
    if (!g_mxr.chunk) *rc = nvn_gpu_buf_create(size, NVN_GPU_MEM_SHARED, NULL, &g_mxr.chunk, err);
    g_mxr.used = 0; g_mxr.size = size; g_mxr.down = nvn_plat_flag("nvk_mesh_slice_down", 1) != 0;
    return nvn_gpu_ok(*rc) && g_mxr.chunk && nvn_gpu_buf_cpu(g_mxr.chunk);
}
// 切一片交换缓冲。从高地址往低地址切（nvk_mesh_slice_down，缺省 1，换块时读）：vkCmdBindIndexBuffer 不带长度，驱动只能当索引一直读到缓冲末尾。
// 往高处切时，后面每一片都落在前面各笔的索引范围里，会按地址判断依赖的驱动也只好让计算等前面的绘制。used 是已经用掉的字节数。
static int mx_alloc(uint64_t bytes, const void *rec) {
    uint64_t al = caps_cached()->min_ssbo_align; if (al < 64) al = 64;
    if (!g_mxr.chunk || (g_mxr.down ? g_mxr.size - g_mxr.used < bytes : (g_mxr.used + al - 1) / al * al + bytes > g_mxr.size)) {
        nvn_gpu_err err = {0}; nvn_gpu_rc rc = {0};
        if (!mx_chunk_next(bytes > MX_CHUNK ? bytes : MX_CHUNK, &err, &rc)) { arena_fail_detail(rc, &err, g_mxr.size); skip("mesh_exchange_alloc_failed", rec); return 0; }
    }
    const uint64_t off = g_mxr.down ? (g_mxr.size - g_mxr.used - bytes) / al * al : (g_mxr.used + al - 1) / al * al;
    g_mx.xo.buf = g_mxr.chunk; g_mx.xo.off = off; g_mx.xo.cpu = nvn_gpu_buf_cpu(g_mxr.chunk) + off; g_mx.bytes = bytes;
    g_mxr.used = g_mxr.down ? g_mxr.size - off : off + bytes; g_mxr.bytes += bytes;
    return 1;
}
// 上几次这一对程序的组数（GPU 写回的抬头）。读到的可能是几帧前的，只当容量的提示。
static struct mx_pair *mx_pair_get(const struct rp_prog *ts, const struct rp_prog *ms, const void *rec) {
    const uint64_t key[2] = {(uint64_t)(uintptr_t)ts, (uint64_t)(uintptr_t)ms};
    struct mx_pair *p = nvn_hm_get(&g_mxr.pairs, key);
    if (!p) {
        if (g_mxr.npair == MX_PAIRS || !(p = calloc(1, sizeof *p))) return NULL;
        p->at = g_mxr.npair++; nvn_hm_put(&g_mxr.pairs, key, p);
        return p;
    }
    const uint64_t now = rp_fu_now();   // 按时间换窗：同一对程序画的东西大小差很多，大的那一笔可能隔几秒才来一次
    if (now - p->t0 > MX_WINDOW_NS) { p->mesh0 = p->mesh; p->task0 = p->task; p->mesh = p->task = 0; p->t0 = now; }
    for (uint32_t i = 0; i < MX_RING && i < p->back; i++) {
        uint32_t *const w = (uint32_t *)(void *)(nvn_gpu_buf_cpu(g_mxr.back) + ((size_t)p->at * MX_RING + (size_t)i) * MX_SLOT);
        const uint32_t cap_t = w[NVK_MESH_WORD(task_cap)], cap_m = w[NVK_MESH_WORD(mesh_cap)];
        const uint32_t m = w[NVK_MESH_WORD(actual_mesh_groups)], t = w[NVK_MESH_WORD(requested)];
        if (!cap_m) continue;
        if (m > p->mesh) p->mesh = m;
        if (cap_t && t > p->task) p->task = t;
        if (m > cap_m || (cap_t && t > cap_t)) { g_mxr.trunc++; nvn_unimpl("draw", "mesh_groups_over_capacity", rec); }
        if (w[NVK_MESH_WORD(guard_tripped)]) { g_mxr.guard++; nvn_unimpl("draw", "mesh_guard_tripped", rec); }
        w[NVK_MESH_WORD(mesh_cap)] = 0;   // 这一格看过了
    }
    return p;
}
static uint32_t mx_room(uint32_t seen, uint32_t first) {
    const uint64_t n = seen ? (uint64_t)seen + seen / 4 + 8 : first;
    return n > 65535 ? 65535 : (uint32_t)n;
}
// 任务 / 网格阶段的程序是计算种类，回放按计算阶段取状态：把它们自己那一行（src）临时搬到计算那一行。版本号全局唯一，跟着内容走
static void mx_row_io(struct mx_row *r, int st, int push, int put) {
#define MX_IO(a, b) do { if (put) memcpy(b, a, sizeof(a)); else memcpy(a, b, sizeof(a)); } while (0)
#define MX_IO1(a, b) do { if (put) (b) = (a); else (a) = (b); } while (0)
    MX_IO(r->key, rp_S.skey[st]); MX_IO(r->ubo, rp_S.ubo[st]); MX_IO(r->ssbo, rp_S.ssbo[st]); MX_IO(r->tex, rp_S.tex[st]);
    MX_IO(r->samp, rp_S.samp[st]); MX_IO(r->img, rp_S.img[st]); MX_IO(r->bound, rp_S.samp_bound[st]);
    MX_IO(r->push, rp_S.push[push]); MX_IO(r->push_ver, rp_S.push_ver[push]);
    MX_IO1(r->sep, rp_tex_sep_gen[st]); MX_IO1(r->vt, rp_V.tex[st]); MX_IO1(r->vs, rp_V.samp[st]); MX_IO1(r->vu, rp_V.ubo[st]);
    MX_IO1(r->vb, rp_V.ssbo[st]); MX_IO1(r->vi, rp_V.img[st]);
#undef MX_IO
#undef MX_IO1
    if (put) rp_S.skey_ok = (uint8_t)((rp_S.skey_ok & ~(1u << st)) | (r->ok ? 1u << st : 0));
    else r->ok = rp_S.skey_ok >> st & 1;
}
static void mx_row_use(int src) {
    static struct mx_row r;
    mx_row_io(&r, src, 0, 0);
    r.sep |= (uint64_t)(src + 1) << 60;   // 分离贴图的代号各阶段各计各的：带上来源，不和计算阶段自己的撞
    mx_row_io(&r, 5, 1, 1);
    rp_args_dirty[5] = 1;
}
// 屏障：前一步写的计数、载荷与网格数据给后一步的计算和间接取参
static void mx_step(nvn_gpu_cmd c) { nvn_gpu_barrier(c, NVN_BARRIER_ORDER_INDIRECT_DATA_BIT | NVN_BARRIER_INVALIDATE_SHADER_BIT); }
static int mx_stage(nvn_gpu_cmd c, int stage, uint32_t groups, uint32_t ind_word, const void *rec) {
    const uint64_t before = g_dispatches;
    mx_row_use(stage == 1 ? 3 : 4);
    g_mx.stage = stage; g_mx.ind_word = ind_word;
    const p_dispatch d = {.x = ind_word ? 1 : (int32_t)groups, .y = 1, .z = 1};
    rp_dispatch(c, &d, rec);
    g_mx.stage = 0; g_mx.ind_word = 0;
    if (g_dispatches == before) return 0;
    mx_step(c);
    return 1;
}
static void mx_helper(nvn_gpu_cmd c, nvn_gpu_pipe p, uint32_t mode, nvn_gpu_buf args, uint64_t args_off, uint32_t ind_word) {
    uint64_t al = caps_cached()->min_ssbo_align; if (al < 4) al = 4;
    const uint64_t pad = args ? args_off % al : 0;
    nvn_gpu_binding b[2]; memset(b, 0, sizeof b);
    b[0].cls = b[1].cls = NVN_GPU_RES_SSBO; b[1].ent = 1;
    b[0].u.b.buf = g_mx.xo.buf; b[0].u.b.off = g_mx.xo.off; b[0].u.b.len = g_mx.bytes;
    if (args) { b[1].u.b.buf = args; b[1].u.b.off = args_off - pad; b[1].u.b.len = pad + 8; } else b[1].u = b[0].u;   // 不读间接参数的几种：绑一个合法的就行
    nvn_gpu_set_pipe(c, p);
    nvn_gpu_bind(c, NVN_GPU_SH_CS, b, p == g_mxr.sched ? 2 : 1);
    if (p == g_mxr.sched) { const struct nvk_mesh_schedule_push job = {mode, (uint32_t)(pad / 4)}; nvn_gpu_push(c, NVN_GPU_SH_CS, 0, &job, sizeof job); }
    if (ind_word) nvn_gpu_dispatch(c, p, 0, 0, 0, g_mx.xo.buf, g_mx.xo.off + 4ull * ind_word);
    else nvn_gpu_dispatch(c, p, 1, 1, 1, NULL, 0);
}
static void mesh_draw_run(nvn_gpu_cmd c, const p_draw *dr, const void *rec, const struct rp_prog **ms_out) {
    // 取两段的程序
    const struct rp_prog *ts = NULL, *ms = NULL;
    mx_row_use(4);
    if (rp_shader_resolve_compute(&ms) || !ms || !ms->mesh) { skip("mesh_program_unresolved", rec); return; }
    const struct nvk_mesh_meta *const mm = &ms->mesh->m;
    if (mm->has_task) {
        if (!(rp_shader_graphics_stages() & 8u)) { skip("mesh_without_task_stage", rec); return; }
        mx_row_use(3);
        if (rp_shader_resolve_compute(&ts) || !ts || !ts->mesh) { skip("task_program_unresolved", rec); return; }
    }
    if (ms->spill_bytes || (ts && ts->spill_bytes)) { skip("mesh_shared_memory_spill", rec); return; }
    { const int a = mx_job_state(ms->sh[0], NULL), b = ts ? mx_job_state(ts->sh[0], NULL) : 1;   // 两段一起排队
      if (!a || !b) { g_mxr.wait++; return; } }
    if (!mx_open(rec)) { g_skips++; return; }
    // 开交换缓冲
    const uint32_t count = dr->ind ? 0 : (uint32_t)dr->count, first = dr->ind ? 0 : (uint32_t)dr->first;
    struct mx_pair *const pr = mx_pair_get(ts, ms, rec);
    const struct nvk_mesh_meta *const tm = ts ? &ts->mesh->m : NULL;
    if (count > 65535) { skip("mesh_group_count", rec); return; }
    uint32_t cap_t = !ts ? 0 : count ? count : mx_room(pr ? pr->task > pr->task0 ? pr->task : pr->task0 : 0, MX_FIRST_TASK);
    uint32_t cap_m = !ts && count ? count : mx_room(pr ? pr->mesh > pr->mesh0 ? pr->mesh : pr->mesh0 : 0, MX_FIRST_MESH);
    const uint64_t lim = (caps_cached()->max_ssbo_range && caps_cached()->max_ssbo_range < MX_CHUNK ? caps_cached()->max_ssbo_range : MX_CHUNK) / 4;
    const uint64_t each = (uint64_t)nvk_mesh_words(mm) + 3ull * mm->max_p + 1, base = NVK_MESH_HEADER_WORDS + 4 + (ts ? (uint64_t)cap_t * nvk_mesh_words(tm) : 0);
    if (base + each > lim) { skip("mesh_exchange_too_large", rec); return; }
    if ((lim - base) / each < cap_m) cap_m = (uint32_t)((lim - base) / each);
    struct nvk_mesh_xo_hdr h;
    const uint32_t words = nvk_mesh_xo_init(&h, tm, mm, cap_t, cap_m, first, count);
    if (!words) { skip("mesh_exchange_layout", rec); return; }
    if (!ts && !dr->ind) {   // 直接给组数、没有任务阶段：抬头就是排好的
        h.mesh_dispatch[0] = count < cap_m ? count : cap_m; h.mesh_dispatch[1] = h.mesh_dispatch[2] = 1;
        h.actual_mesh_groups = count; h.draw[1] = 1;
    }
    nvn_gpu_buf ib = NULL; uint64_t ioff = 0;
    if (dr->ind && (!rp_buf_resolve(c, dr->ind, 8, &ib, &ioff) || (ioff & 3))) { skip("indirect_buffer_unresolved", rec); return; }
    if (!mx_alloc((uint64_t)words * 4, rec)) return;
    memcpy(g_mx.xo.cpu, &h, sizeof h); g_mx.index_base = h.index_base;
    // 录派发
    if (!rp_pass_is_open || rp_pass_is_open()) g_mxr.cut++;
    rp_pass_flush_for(c, NULL, 0, NULL, 0, NULL, 0);
    { const uint32_t bar = rp_pass_take_barrier();   // 之前的写对这几步可见（同 iq_get）
      if (bar || g_compute_access.n) { nvn_gpu_barrier(c, g_compute_access.n ? bar | NVN_BARRIER_INVALIDATE_SHADER_BIT : bar); rp_access_clear(&g_compute_access); } }
    if (dr->ind) { mx_helper(c, g_mxr.sched, ts ? NVK_MESH_CLAMP_TASKS : NVK_MESH_ONLY_INDIRECT, ib, ioff, 0); mx_step(c); }
    if (ts) {
        if (!mx_stage(c, 1, count, dr->ind ? NVK_MESH_WORD(task_dispatch) : 0, rec)) return;
        mx_helper(c, g_mxr.sched, NVK_MESH_SCAN, NULL, 0, 0); mx_step(c);
    }
    if (!mx_stage(c, 2, h.mesh_dispatch[0], !ts && !dr->ind ? 0 : NVK_MESH_WORD(mesh_dispatch), rec)) return;
    mx_helper(c, g_mxr.expand, 0, NULL, 0, NVK_MESH_WORD(mesh_dispatch));
    mx_step(c);
    if (pr)   // 每一笔都抄回抬头：下几帧按它开容量
        nvn_gpu_copy_buf(c, g_mx.xo.buf, g_mx.xo.off, g_mxr.back, ((uint64_t)pr->at * MX_RING + pr->back++ % MX_RING) * MX_SLOT, 4 * (NVK_MESH_WORD(guard_tripped) + 1));
    nvn_gpu_compute_to_graphics(c);
    rp_access_clear(&g_compute_access);
    *ms_out = ms;
}
static void mesh_draw(nvn_gpu_cmd c, const p_draw *dr, const void *rec) {
    struct rp_rec *const R = rp_rec_cur;
    const uint32_t gst = rp_shader_graphics_stages();
    if (dr->mdi_cnt || dr->tfc || rp_S.tf_on) { skip("mesh_draw_form", rec); return; }
    if (rp_S.rast_discard) { skip("mesh_rasterizer_discard", rec); return; }
    if (!(gst & 16u)) { skip("mesh_stage_missing", rec); return; }
    if (!rp_shader_mesh_program) { skip("mesh_unsupported", rec); return; }
    if (!dr->ind && !dr->count) return;
    if (!dr->ind && dr->count < 0) { skip("mesh_group_count", rec); return; }
    static struct mx_row own; const uint8_t own_dirty = rp_args_dirty[5];
    const struct rp_prog *ms = NULL;
    mx_row_io(&own, 5, 1, 0);
    mesh_draw_run(c, dr, rec, &ms);
    mx_row_io(&own, 5, 1, 1); rp_args_dirty[5] = own_dirty;
    g_prog = NULL; g_pipe = NULL; g_pipe_cmd = NULL; rp_dirty_all();   // 后端的当前管线换成了计算管线，程序也换了：全部重取重发
    if (ms) {   // 光栅半边：一笔带索引的间接绘制，状态照旧用游戏的
        const p_draw tri = {.prim = 4, .instances = 1, .ind = 1};
        g_mx.prog = ms; rp_mesh_raster = 1;
        rp_draw_body(c, &tri, NULL, rec);
        g_mx.prog = NULL; rp_mesh_raster = 0;
        g_prog = NULL; rp_dirty_all();
    }
    g_mx.bytes = 0;
    if (!(++g_mxr.draws & 4095)) {
        char b[260]; snprintf(b, sizeof b, "网格绘制 %llu 笔：交换缓冲 %llu MB，收通道 %llu 次，超容量 %llu 次，越界保护 %llu 次，等管线 %llu 笔，程序对 %u", (unsigned long long)g_mxr.draws,
            (unsigned long long)(g_mxr.bytes >> 20), (unsigned long long)g_mxr.cut, (unsigned long long)g_mxr.trunc, (unsigned long long)g_mxr.guard, (unsigned long long)g_mxr.wait, g_mxr.npair);
        nvn_plat_log(NVN_PLAT_LOG_INFO, "replay", b);
    }
}
void rp_mesh_enable(void) { g_mesh_draw = mesh_draw; }
#ifdef S2A_GPU_LAND_TEST
nvn_gpu_buf rp_test_mesh_alloc(uint64_t bytes, uint64_t *off) { if (!mx_alloc(bytes, NULL)) return NULL; if (off) *off = g_mx.xo.off; return g_mx.xo.buf; }   // off：这一片在块里的偏移
uint32_t rp_test_mesh_old(void) { return g_mxr.nold; }
#endif
