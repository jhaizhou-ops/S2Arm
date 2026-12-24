// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 整池存储纹素写回。真 rp_buf + nvn_dirty（含落地自身触发的写故障），只替换提交和缓冲后端。
#ifndef S2A_GPU_LAND_TEST
#define S2A_GPU_LAND_TEST
#define TBUF_OWN_COPY_HOOK
#endif
#include "rp_buf.c"
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <sys/mman.h>
#include <unistd.h>

static uint8_t *pool, *alias_pool;
static size_t ps;
static uint64_t serial = 1, completed;
static int failures, tracked, fail_create, fail_map, missing_readbacks, xobj_rejects, recheck;
static int (*fence_wait_hook)(uint64_t);
static pthread_mutex_t wait_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wait_cv = PTHREAD_COND_INITIALIZER;
static int wait_arm, wait_entered, wait_release;
static nvn_gpu_buf unmapped;
static uint8_t *resolve_bytes(size_t bytes);
static uint8_t *between_passes, *after_copy, *next_gpu_write;
static uint64_t uploaded;
static int ordered_copies, result_copies, live_buffers;
static uint8_t *upload;   // 模拟已录入、尚未写到镜像的上传
#define CHECK(cond) do { if (!(cond)) { failures++; fprintf(stderr, "tracked=%d line=%d: %s\n", tracked, __LINE__, #cond); } } while (0)

struct module;
struct module *module_of(const void *p) { (void)p; return NULL; }
static int (*fault)(void *, int, void *);
void dm_fault_hook_register(int (*fn)(void *, int, void *)) { fault = fn; }
void dm_guest_write_prep_register(void (*fn)(void *, size_t)) { (void)fn; }
void dm_log(const char *fmt, ...) { (void)fmt; }
void nvn_dirty_reset_session(void);
static void on_signal(int sig, siginfo_t *si, void *uc) {
    if (!fault || !fault(si->si_addr, 1, uc)) signal(sig, SIG_DFL);
}
int nvn_plat_flag(const char *name, int def) { (void)name; return def; }
void nvn_plat_log(int level, const char *cls, const char *msg) { (void)level; (void)cls; (void)msg; }
uint64_t nvn_unimpl(const char *cls, const char *name, const void *site) {
    if (!strcmp(cls, "buf") && !strcmp(name, "pool_tbuf_missing_readback")) { missing_readbacks++; return 1; }
    if (!strcmp(cls, "buf") && !strcmp(name, "pool_tbuf_cross_object_alias")) { xobj_rejects++; return 1; }
    (void)site; fprintf(stderr, "%s/%s\n", cls, name); failures++; return 1;
}
#ifdef TBUF_OWN_COPY_HOOK
void rp_test_pool_gone(void) {}
void rp_test_land_copy(void *dst, const void *src, size_t n) {
    if (__atomic_load_n(&wait_arm, __ATOMIC_ACQUIRE)) {
        pthread_mutex_lock(&wait_mu);
        if (wait_arm) {
            wait_entered = 1;
            pthread_cond_broadcast(&wait_cv);
            while (!wait_release) pthread_cond_wait(&wait_cv, &wait_mu);
            wait_arm = 0;
        }
        pthread_mutex_unlock(&wait_mu);
    }
    memcpy(dst, src, n);
    if (after_copy) {
        *after_copy = 0xc7;   // 锁外拷完、撤登记之前的 CPU 写
        after_copy = NULL;
        *next_gpu_write = 0x91;   // 推进 CPU 副本也不能重读镜像，旁边这字节属于下一提交
        if (recheck) CHECK(resolve_bytes(ps)[260] != 0xc7);   // 确定写尚未撤账，不能上传
    }
}
#endif
void rp_perf_add(int id, uint64_t v) {
    (void)v;
    // 首笔已经发布给客体，下一笔这时才写同一镜像。不能把这个新值推进下一笔基线。
    if (id == RP_PERF_LAND_N && between_passes) {
        CHECK(pool[0] == 0x41);
        *between_passes = 0x42;
        between_passes = NULL;
    }
}
uint64_t rp_sub_serial(void) { return serial; }
uint64_t rp_sub_fence(void) { return serial; }
int rp_fence_done(uint64_t f) { return f <= completed; }
nvn_gpu_rc nvn_gpu_fence_wait(uint64_t v, uint64_t timeout_ns, nvn_gpu_err *err) {
    (void)timeout_ns; (void)err;
    if (v <= completed) return (nvn_gpu_rc){NVN_GPU_OK};
    if (fence_wait_hook && fence_wait_hook(v)) return (nvn_gpu_rc){NVN_GPU_OK};
    return (nvn_gpu_rc){NVN_GPU_E_TIMEOUT};
}
int rp_pass_is_open(void) { return 0; }
uint64_t rp_pool_mirror_epoch(const uint8_t *m, uint64_t size) { (void)m; (void)size; return 1; }
nvn_gpu_cmd rp_xfer_cmd(uint64_t *last) { if (last) *last = serial; return (nvn_gpu_cmd)(uintptr_t)1; }
int rp_pool_find(uint64_t addr, uint64_t len, const uint8_t **mem, uint64_t *size) {
    uint8_t *pools[2] = {pool, alias_pool};
    for (int i = 0; i < 2; i++) {
        if (!pools[i]) continue;
        uint64_t off = addr - (uintptr_t)pools[i];
        if (!len || off >= 4 * ps || len > 4 * ps - off) continue;
        if (mem) *mem = pools[i];
        if (size) *size = 4 * ps;
        return 1;
    }
    return 0;
}
nvn_gpu_rc nvn_gpu_buf_create(uint64_t bytes, int mem, const void *init, nvn_gpu_buf *out, nvn_gpu_err *err) {
    (void)mem; (void)init; (void)err;
    *out = fail_create ? NULL : calloc(1, bytes);
    if (*out) live_buffers++;
    if (fail_map) unmapped = *out;
    return (nvn_gpu_rc){*out ? NVN_GPU_OK : NVN_GPU_E_OOM};
}
void nvn_gpu_buf_release(nvn_gpu_buf b, nvn_gpu_retired_fn fn, void *user) { (void)fn; (void)user; live_buffers--; free(b); }
uint8_t *nvn_gpu_buf_cpu(nvn_gpu_buf b) { return b == unmapped ? NULL : (uint8_t *)b; }
void nvn_gpu_caps_get(nvn_gpu_caps *caps) { memset(caps, 0, sizeof *caps); }
void nvn_gpu_copy_buf(nvn_gpu_cmd c, nvn_gpu_buf s, uint64_t so, nvn_gpu_buf d, uint64_t off, uint64_t n) {
    CHECK(c && s != d);
    if (off) ordered_copies++; else result_copies++;
    if (upload && off) { memcpy(s, upload, 4 * ps); free(upload); upload = NULL; }
    memmove((uint8_t *)d + off, (uint8_t *)s + so, n);
}
void nvn_gpu_buf_write(nvn_gpu_cmd c, nvn_gpu_buf d, uint64_t off, const void *src, uint64_t n) {
    CHECK(c); uploaded += n;
    if (upload) { CHECK(off + n <= 4 * ps); memcpy(upload + off, src, n); }
    else memcpy((uint8_t *)d + off, src, n);
}

// 直接调用登记接口的夹具没有 rp_exec。下一提交第一次解析前兑现上一笔的段末拷贝，
// 最后一笔则在模拟完成事件前兑现。中途到达的回调不能让下一笔提前执行。
static void seal(uint64_t sub) { rp_buf_tbuf_seal((nvn_gpu_cmd)(uintptr_t)1, sub); }
static uint8_t *resolve_bytes(size_t bytes) {
    static uint64_t last;
    if (last && last != serial) seal(last);
    last = serial;
    nvn_gpu_buf b = NULL;
    if (!rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)pool, bytes, &b, NULL) || !b) abort();
    return nvn_gpu_buf_cpu(b);
}
static uint8_t *resolve(void) { return resolve_bytes(4 * ps); }
static uint64_t note(size_t off, size_t len, unsigned source) {
    int merged = 0;
    uint64_t key = 0, id = rp_buf_gpu_write_note_source((uintptr_t)pool + off, len, len, &key, &merged, source);
    CHECK(id && key == (uintptr_t)pool && !merged);
    return id;
}
static void land(uint64_t id) {
    uint64_t sub = 0;
    buf_lock();
    const struct shadow *s = shadow_lookup_locked(pool);
    for (int i = 0; s && i < s->ngw; ++i)
        if (s->gw[i].id == id && s->gw[i].baseline) { sub = s->gw[i].sub; break; }
    buf_unlock();
    if (sub) seal(sub);
    rp_buf_gpu_write_land((uintptr_t)pool, id, 1);
}

enum scenario { TWO_BUFFERS, TWO_SUBMITS, CPU_BETWEEN, CPU_BEFORE_NOTE, SAME_PAGE, ORDINARY };
static void run(enum scenario test) {
    const unsigned source = test == ORDINARY ? NVN_GPU_LAND_OTHER : NVN_GPU_LAND_POOL_TBUF;
    memset(pool, 0x17, 4 * ps);
    if (tracked) nvn_dirty_add_range(pool, 4 * ps);
    CHECK(!!nvn_dirty_tracked(pool, 4 * ps) == tracked);
    uint8_t *m = resolve();
    if (test == TWO_BUFFERS) {
        uint64_t a = note(0, 256, source), b = note(1024, 256, source);
        memset(m, 0x55, 256); memset(m + 1024, 0x66, 256);
        land(a); land(b);
        CHECK(pool[0] == 0x55 && pool[1024] == 0x66);
        completed = serial++;
        m = resolve();
        CHECK(m[0] == 0x55 && m[1024] == 0x66);
    } else if (test == CPU_BEFORE_NOTE) {
        pool[2 * ps] = 0xc2;
        uint64_t a = note(0, 4 * ps, source);
        m[2 * ps + 1] = 0x48;
        land(a);
        CHECK(pool[2 * ps] == 0xc2 && pool[2 * ps + 1] == 0x48);
    } else if (test == SAME_PAGE) {
        uint64_t a = note(0, 256, source);
        memset(m, 0x44, 256);
        pool[2048] = 0xee; pool[7] = 0xcc;
        land(a);
        CHECK(pool[0] == 0x44 && pool[7] == 0xcc && pool[8] == 0x44 && pool[2048] == 0xee);
    } else {
        uint64_t a = note(0, 4 * ps, source);
        memset(m, 0x11, ps);
        serial++;
        if (test == CPU_BETWEEN) pool[2 * ps] = 0xc1;
        CHECK(resolve() == m);
        uint64_t b = note(0, 4 * ps, source);
        land(a); completed = serial - 1;
        CHECK(pool[0] == 0x11);
        memset(m, 0x22, ps); memset(m + ps, 0x33, ps);
        m[1] = 0x17;   // 第二次写回第一次派发前的值
        land(b); completed = serial++;
        CHECK(pool[0] == 0x22 && pool[1] == 0x17 && pool[ps] == 0x33);
        if (test == CPU_BETWEEN) CHECK(pool[2 * ps] == 0xc1);
        m = resolve();
        CHECK(m[0] == 0x22 && m[1] == 0x17 && m[ps] == 0x33);
        if (test == CPU_BETWEEN) CHECK(m[2 * ps] == 0xc1);
    }
    CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes);
    rp_buf_reset();
    if (tracked) nvn_dirty_remove_range(pool);
    completed = serial++;
}
enum flight { LIVE_REREAD, EVERY_FRAME, CPU_GPU, CPU_GPU_SAME_SUB, ORDERED_CHAIN, MIXED, MIXED_LAND, NO_ECHO, FENCE_DONE, LAND_BEFORE_UPLOAD };
static void in_flight(enum flight test) {
    memset(pool, 0x17, 4 * ps);
    if (tracked) nvn_dirty_add_range(pool, 4 * ps);
    if (test == FENCE_DONE) rp_buf_hold_begin();
    uint8_t *m = resolve_bytes(ps);
    const unsigned source = NVN_GPU_LAND_POOL_TBUF;
    uint64_t first = note(0, ps, source);
    if (test != CPU_GPU_SAME_SUB) serial++;
    if (test == LIVE_REREAD) {
        m[0] = 0x41;
        CHECK(resolve_bytes(ps) == m);
        uint64_t second = note(0, ps, source);
        between_passes = m;
        land(first);
        CHECK(!between_passes && pool[0] == 0x41 && m[0] == 0x42);
        land(second);
        CHECK(pool[0] == 0x42);
    } else if (test == EVERY_FRAME) {
        for (int i = 0; i < 5; i++) {
            pool[23] = (uint8_t)(0x60 + i);
            uploaded = 0;
            CHECK(resolve_bytes(ps) == m && m[23] == 0x60 + i);
            CHECK(uploaded == 1);
            uint64_t next = note(0, ps, source);
            land(first);
            first = next;
            completed = serial++ - 1;
        }
        land(first);
        CHECK(pool[23] == 0x64);
    } else if (test == NO_ECHO) {
        m[2] = 0xb2;
        pool[0] = 0xc0;
        CHECK(resolve_bytes(ps) == m);
        uint64_t second = note(0, ps, source);
        land(first);
        CHECK(pool[2] == 0xb2);
        // 前笔落地同样会记脏。把它重传会盖掉后笔已经算出的新值。
        serial++;
        m[2] = 0xd2; pool[1] = 0xc1;
        uploaded = 0;
        CHECK(resolve_bytes(ps) == m && m[1] == 0xc1 && m[2] == 0xd2 && uploaded == 1);
        land(second);
        CHECK(pool[0] == 0xc0 && pool[1] == 0xc1 && pool[2] == 0xd2);
    } else if (test == MIXED_LAND) {
        uint64_t definite = note(1, 2, NVN_GPU_LAND_OTHER);
        m[1] = 0xb1;
        serial++;
        CHECK(resolve_bytes(ps) == m);
        uint64_t second = note(0, ps, source);
        // 前一笔有自己的只读暂存，尚不包含后来的确定写。
        rp_buf_gpu_write_land_from((uintptr_t)pool, first, 1, pool);
        land(definite);
        serial++;
        m[1] = 0xd1; pool[3] = 0xc3;
        uploaded = 0;
        CHECK(resolve_bytes(ps) == m && m[1] == 0xd1 && m[3] == 0xc3 && uploaded == 1);
        land(second);
        CHECK(pool[1] == 0xd1 && pool[3] == 0xc3);
    } else if (test == MIXED) {
        uint64_t definite = note(1, 2, NVN_GPU_LAND_OTHER);
        m[1] = 0xb1; m[2] = 0xb2; m[4] = 0xb4;
        memset(pool, 0xc0, 4);
        uploaded = 0;
        CHECK(resolve_bytes(ps) == m && m[0] == 0xc0 && m[3] == 0xc0);
        CHECK(uploaded == 2 && m[1] == 0xb1 && m[2] == 0xb2 && m[4] == 0xb4);
        land(first); land(definite);
        CHECK(pool[0] == 0xc0 && pool[1] == 0xb1 && pool[2] == 0xb2 && pool[3] == 0xc0 && pool[4] == 0xb4);
    } else {
        if (test == FENCE_DONE) completed = serial - 1;   // 栅栏已到，落地回调尚未执行
        m[0] = 0xb0; m[2] = 0xb2;
        pool[0] = 0xc0;
        if (test != ORDERED_CHAIN) pool[1] = 0xc1;
        uploaded = 0; ordered_copies = 0;
        if (test == LAND_BEFORE_UPLOAD) {
            // 录制上传时第一笔仍在途，在 GPU 真正执行上传之前先完成第一笔回写。
            upload = malloc(4 * ps);
            if (!upload) abort();
            memcpy(upload, m, 4 * ps);
        }
        CHECK(resolve_bytes(ps) == m);
        if (test == LAND_BEFORE_UPLOAD) {
            CHECK(m[0] == 0xb0 && upload[0] == 0xc0 && upload[2] == 0xb2);
            land(first);
        }
        CHECK(uploaded == (test == ORDERED_CHAIN ? 1u : 2u));
        uint64_t second = note(0, ps, source);
        CHECK(ordered_copies == 1);
        CHECK(m[0] == 0xc0 && m[1] == (test == ORDERED_CHAIN ? 0x17 : 0xc1) && m[2] == 0xb2);
        m[0] = 0xd0;
        uint64_t third = 0;
        if (test == ORDERED_CHAIN) {
            serial++;
            pool[1] = 0xc1;
            uploaded = 0;
            CHECK(resolve_bytes(ps) == m && m[0] == 0xd0 && m[1] == 0xc1 && m[2] == 0xb2);
            CHECK(uploaded == 1);
            third = note(0, ps, source);
            CHECK(ordered_copies == 2);
            m[1] = 0xd1;
        }
        if (test != LAND_BEFORE_UPLOAD) land(first);
        land(second);
        if (third) land(third);
        CHECK(pool[0] == 0xd0 && pool[1] == (third ? 0xd1 : 0xc1) && pool[2] == 0xb2);
    }
    if (test == FENCE_DONE) rp_buf_hold_end();
    CHECK(!upload);
    free(upload); upload = NULL;
    CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes);
    rp_buf_reset();
    if (tracked) nvn_dirty_remove_range(pool);
    completed = serial++;
}
// 确认实际走到指定追踪路径，尤其不能让日志退回逐页而把两次逐页算成两档。
static void check_tracking(int mode) {
    buf_lock();
    const struct shadow *s = shadow_lookup_locked(pool);
    CHECK(s && s->untracked == (mode == 0) && s->m[s->chosen].path == (mode == 2 ? MP_LOG : MP_PLAIN));
    buf_unlock();
}
static void ordered_before_note(int mode, int deferred) {
    const size_t n = 4 * ps, k = 2 * ps + 7;
    memset(pool, 0x28, n);
    if (tracked) nvn_dirty_add_range(pool, n);
    uint8_t *m = resolve();
    // 本提交已读过镜像，重传只能走有序拷贝。分别模拟立即执行和取快照前才执行。
    pool[k] = 0x17;
    buf_invalidate_written((uintptr_t)pool + k, 1);
    if (deferred) {
        upload = malloc(n);
        if (!upload) abort();
        memcpy(upload, m, n);
    }
    uploaded = 0;
    CHECK(resolve() == m && uploaded > 0);
    CHECK(deferred ? (m[k] == 0x28 && upload[k] == 0x17) : m[k] == 0x17);
    pool[k] = 0xc1;
    ordered_copies = 0;
    uint64_t first = note(0, n, NVN_GPU_LAND_POOL_TBUF);
    CHECK(!upload && ordered_copies == 1);
    m[k + 1] = 0xb2;
    serial++;
    CHECK(resolve() == m);
    check_tracking(mode);
    printf("ordered-before-note mode=%d deferred=%d next=%02x expected=c1\n", mode, deferred, m[k]);
    CHECK(m[k] == 0xc1 && m[k + 1] == 0xb2);
    uint64_t second = note(0, n, NVN_GPU_LAND_POOL_TBUF);
    land(first);
    land(second);
    CHECK(pool[k] == 0xc1 && pool[k + 1] == 0xb2);
    CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes);
    rp_buf_reset();
    if (tracked) nvn_dirty_remove_range(pool);
    completed = serial++;
}
static void cpu_aba(int mode) {
    const size_t n = 4 * ps, k = 4096 + 7;
    uint8_t *staged = malloc(2 * n);
    if (!staged) abort();
    memset(pool, 0x17, n);
    if (tracked) nvn_dirty_add_range(pool, n);
    uint8_t *m = resolve();
    uint64_t first = note(0, n, NVN_GPU_LAND_POOL_TBUF);
    m[k - 1] = 0xb0; m[k] = 0xb1; m[k + 1] = 0xb2;
    memcpy(staged, m, n);
    serial++;
    pool[k] = 0xc1;
    uploaded = 0;
    CHECK(resolve() == m && uploaded == 1 && m[k] == 0xc1);
    uint64_t second = note(0, n, NVN_GPU_LAND_POOL_TBUF);
    memcpy(staged + n, m, n);
    serial++;
    pool[k] = 0x17;
    uploaded = 0;
    CHECK(resolve() == m && uploaded == 1 && m[k] == 0x17);
    check_tracking(mode);
    uint64_t third = note(0, n, NVN_GPU_LAND_POOL_TBUF);
    // 第一笔的独立读回仍是 B，不能拿当前镜像 A 代替。相邻两个字节仍须发布。
    rp_buf_gpu_write_land_from((uintptr_t)pool, first, 1, staged);
    printf("cpu-aba mode=%d after-first=%02x expected=17\n", mode, pool[k]);
    CHECK(pool[k - 1] == 0xb0 && pool[k] == 0x17 && pool[k + 1] == 0xb2);
    rp_buf_gpu_write_land_from((uintptr_t)pool, second, 1, staged + n);
    m[k] = 0xd1;
    land(third);
    CHECK(pool[k] == 0xd1 && !rp_buf_gpu_unlanded() && !g_tbuf_bytes);
    rp_buf_reset();
    if (tracked) nvn_dirty_remove_range(pool);
    completed = serial++;
    free(staged);
}
// 第一笔还在途。无关字节引发有序上传，第二笔两次派发复用登记。
// 第一笔回调卡在两次写之间，不能把第二笔的中间值发布给客体。
static void ordered_final(int mode, uint8_t final) {
    const unsigned source = NVN_GPU_LAND_POOL_TBUF;
    memset(pool, 0x17, 4 * ps);
    if (tracked) nvn_dirty_add_range(pool, 4 * ps);
    uint8_t *m = resolve_bytes(ps);
    uint64_t a = note(0, ps, source);
    serial++;
    pool[100] = 0xc0;
    CHECK(resolve_bytes(ps) == m);
    int inputs = ordered_copies;
    uint64_t b = note(0, ps, source), key;
    CHECK(ordered_copies == inputs + 1);
    int merged = 0;
    CHECK(rp_buf_gpu_write_note_source((uintptr_t)pool, ps, ps, &key, &merged, source) == b && merged);
    check_tracking(mode);
    int copies = result_copies;
    m[0] = 0x41;
    land(a);
    CHECK(result_copies == copies);
    CHECK(pool[0] == 0x17);
    m[0] = final;
    seal(serial);
    land(b);
    CHECK(result_copies == copies + 1);
    completed = serial++;
    CHECK(pool[0] == final && pool[100] == 0xc0);
    CHECK(resolve_bytes(ps)[0] == final);
    printf("ordered-final mode=%d guest=%02x expected=%02x\n", mode, pool[0], final);
    CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes);
    rp_buf_reset();
    if (tracked) nvn_dirty_remove_range(pool);
    completed = serial++;
}
// F5：先前的确定写从活镜像读到后两次派发之间的值。用独立暂存作对照。
static void definite_then_tbuf(int mode, int staged, uint8_t final) {
    memset(pool, 0x17, 4 * ps);
    if (tracked) nvn_dirty_add_range(pool, 4 * ps);
    uint8_t *m = resolve_bytes(ps), sample[64];
    uint64_t d = note(256, sizeof sample, NVN_GPU_LAND_OTHER);
    memset(m + 256, 0x91, sizeof sample);
    memcpy(sample, m + 256, sizeof sample);
    serial++;
    CHECK(resolve_bytes(ps) == m);
    int inputs = ordered_copies;
    uint64_t b = note(0, ps, NVN_GPU_LAND_POOL_TBUF);
    CHECK(ordered_copies == inputs + 1);
    check_tracking(mode);
    m[260] = 0x41;
    if (staged) rp_buf_gpu_write_land_from((uintptr_t)pool, d, 1, sample);
    else land(d);
    CHECK(pool[260] == (staged ? 0x91 : 0x41));
    pool[261] = 0xc1;   // 同页 CPU 写，GPU 未碰
    m[260] = final;     // 0x91 时整块终值与派发输入相同
    land(b);
    completed = serial++;
    printf("definite-then-tbuf mode=%d staged=%d guest=%02x expected=%02x\n", mode, staged, pool[260], final);
    CHECK(pool[260] == final);
    CHECK(pool[259] == 0x91 && pool[261] == 0xc1);
    m = resolve_bytes(ps);
    CHECK(m[260] == final);
    CHECK(m[259] == 0x91 && m[261] == 0xc1);
    CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes);
    rp_buf_reset();
    if (tracked) nvn_dirty_remove_range(pool);
    completed = serial++;
}
static void definite_after_copy(int mode, int staged) {
    memset(pool, 0x17, 4 * ps);
    if (tracked) nvn_dirty_add_range(pool, 4 * ps);
    uint8_t *m = resolve_bytes(ps);
    uint64_t a = note(0, ps, NVN_GPU_LAND_POOL_TBUF), d = note(256, 64, NVN_GPU_LAND_OTHER);
    serial++;
    CHECK(resolve_bytes(ps) == m);
    uint64_t b = note(0, ps, NVN_GPU_LAND_POOL_TBUF);
    land(a);
    after_copy = pool + 260; next_gpu_write = m + 261;
    if (staged) {
        uint8_t sample[64];
        memcpy(sample, m + 256, sizeof sample);
        rp_buf_gpu_write_land_from((uintptr_t)pool, d, 1, sample);
    } else land(d);
    CHECK(!after_copy && pool[260] == 0xc7);
    serial++;
    uploaded = 0;
    m = resolve_bytes(ps);
    check_tracking(mode);
    printf("definite-after-copy mode=%d staged=%d recheck=%d next=%02x expected=c7\n", mode, staged, recheck, m[260]);
    CHECK(m[260] == 0xc7 && m[261] == 0x91 && uploaded == 1);
    land(b);
    CHECK(pool[260] == 0xc7 && pool[261] == 0x91 && !rp_buf_gpu_unlanded() && !g_tbuf_bytes);
    rp_buf_reset();
    if (tracked) nvn_dirty_remove_range(pool);
    completed = serial++;
}
// 普通写先解析同页的另一段；第一次绑定纹素区间时，即便没有页代号也要带入新值。
static void first_after_definite(int mode) {
    memset(pool, 0x17, 4 * ps);
    if (tracked) nvn_dirty_add_range(pool, 4 * ps);
    uint8_t *m = resolve_bytes(16);
    uint64_t d = note(0, 16, NVN_GPU_LAND_OTHER);
    m[0] = 0x91;
    pool[260] = 0xc7;
    nvn_gpu_buf buf;
    CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)pool + 256, 64, &buf, NULL));
    uint64_t a = note(256, 64, NVN_GPU_LAND_POOL_TBUF);
    check_tracking(mode);
    CHECK(m[260] == 0xc7 && m[0] == 0x91);
    land(d); land(a);
    CHECK(pool[260] == 0xc7 && pool[0] == 0x91 && !g_tbuf_bytes);
    rp_buf_reset();
    if (tracked) nvn_dirty_remove_range(pool);
    completed = serial++;
}
static void ordered_and_cleanup(void) {
    // 上一提交还未完成，下一提交只能录有序上传。登记时映射仍是旧值，基线必须取上传后的值。
    memset(pool, 0x17, 4 * ps);
    uint8_t *m = resolve();
    serial++;
    memset(pool, 0x28, 4 * ps);
    upload = calloc(1, 4 * ps);
    if (!upload) abort();
    CHECK(resolve() == m && m[0] == 0x17 && upload[0] == 0x28);
    uint64_t key;
    fail_create = 1;
    CHECK(!rp_buf_gpu_write_note_source((uintptr_t)pool, 256, 256, &key, NULL, NVN_GPU_LAND_POOL_TBUF));
    fail_create = 0;
    CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes);
    uint64_t id = note(4 * ps - 2, 2, NVN_GPU_LAND_POOL_TBUF);
    CHECK(!upload && m[0] == 0x28);
    m[4 * ps - 1] = 0x39;
    land(id);
    CHECK(pool[4 * ps - 1] == 0x39 && pool[4 * ps - 2] == 0x28 && !g_tbuf_bytes);
    completed = serial++;
    resolve();
    // 非有序基线也必须预留独立终值。建缓冲失败、映射失败、漏录和提交失败都撤干净。
    int old_live = live_buffers;
    fail_create = 1;
    CHECK(!rp_buf_gpu_write_note_source((uintptr_t)pool, 256, 256, &key, NULL, NVN_GPU_LAND_POOL_TBUF));
    fail_create = 0; fail_map = 1;
    CHECK(!rp_buf_gpu_write_note_source((uintptr_t)pool, 256, 256, &key, NULL, NVN_GPU_LAND_POOL_TBUF));
    fail_map = 0; unmapped = NULL;
    CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes && live_buffers == old_live);
    id = note(0, 256, NVN_GPU_LAND_POOL_TBUF);
    m[0] = 0x61;
    rp_buf_gpu_write_land((uintptr_t)pool, id, 1);   // 故意漏掉段末快照
    CHECK(missing_readbacks == 1 && pool[0] == 0x28 && !rp_buf_gpu_unlanded() && !g_tbuf_bytes);
    id = note(0, 256, NVN_GPU_LAND_POOL_TBUF);
    m[0] = 0x62;
    seal(serial);
    rp_buf_gpu_write_land((uintptr_t)pool, id, 0);
    CHECK(pool[0] == 0x28 && !rp_buf_gpu_unlanded() && !g_tbuf_bytes && live_buffers == old_live);
    // 读回暂存和掩码：仅第二个 4 KiB 块有 GPU 结果，未选中的块不落。
    uint8_t staged[8192];
    memset(staged, 0x53, sizeof staged);
    id = note(0, sizeof staged, NVN_GPU_LAND_POOL_TBUF);
    uint32_t bits = 2;
    rp_buf_gpu_write_land_masked((uintptr_t)pool, id, 1, staged, &(nvn_gpu_readback_mask){.bits = &bits});
    CHECK(pool[0] == 0x28 && pool[4096] == 0x53 && !g_tbuf_bytes);
    id = note(0, 256, NVN_GPU_LAND_POOL_TBUF);
    rp_buf_gpu_write_land((uintptr_t)pool, id, 0);
    CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes);
    id = note(0, 256, NVN_GPU_LAND_POOL_TBUF);
    CHECK(g_tbuf_bytes == sizeof(struct tbuf_baseline) + 3 * 256 + 32);
    // 再登记一份时差一个字节，必须拒绝且不改变已有登记及预算。
    size_t charged = g_tbuf_bytes;
    g_tbuf_bytes = TBUF_BASELINE_LIMIT - charged + 1;
    CHECK(!rp_buf_gpu_write_note_source((uintptr_t)pool + 512, 256, 256, &key, NULL, NVN_GPU_LAND_POOL_TBUF));
    CHECK(g_tbuf_bytes == TBUF_BASELINE_LIMIT - charged + 1 && rp_buf_gpu_unlanded() == 1);
    g_tbuf_bytes = charged;
    rp_buf_reset();
    land(id);   // 重置后迟到的回调
    CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes);
}
struct xo_wait_arg { uint64_t key, id, out_id; uint8_t *addr; size_t len; int done; };
static void *xo_land_thread(void *p) {
    struct xo_wait_arg *a = p;
    rp_buf_gpu_write_land(a->key, a->id, 1);
    return NULL;
}
static void *xo_note_thread(void *p) {
    struct xo_wait_arg *a = p;
    uint64_t key = 0; int merged = 0;
    a->out_id = rp_buf_gpu_write_note_source((uintptr_t)a->addr, a->len, a->len, &key, &merged, NVN_GPU_LAND_POOL_TBUF);
    __atomic_store_n(&a->done, 1, __ATOMIC_RELEASE);
    return NULL;
}
struct xo_q_ent { uint64_t key, id, sub; };
static struct xo_q_ent xo_q[512];
static int xo_q_head, xo_q_tail;
static void xo_q_reset(void) { xo_q_head = xo_q_tail = 0; }
static void xo_q_push(uint64_t key, uint64_t id, uint64_t sub) {
    CHECK(xo_q_tail < (int)(sizeof xo_q / sizeof xo_q[0]));
    if (xo_q_tail < (int)(sizeof xo_q / sizeof xo_q[0])) xo_q[xo_q_tail++] = (struct xo_q_ent){key, id, sub};
}
static int xo_q_drain_to(uint64_t fence) {
    if (fence >= serial) return 0;
    if (fence > completed) completed = fence;
    while (xo_q_head < xo_q_tail && xo_q[xo_q_head].sub <= completed) {
        struct xo_q_ent e = xo_q[xo_q_head++];
        rp_buf_gpu_write_land(e.key, e.id, 1);
    }
    return 1;
}
static uint64_t xo_rs;
static uint32_t xo_rnd(uint32_t n) {
    xo_rs ^= xo_rs << 13; xo_rs ^= xo_rs >> 7; xo_rs ^= xo_rs << 17;
    return (uint32_t)(xo_rs >> 32) % n;
}
static size_t xo_virt_of(const int order[4], size_t p) {
    const size_t pg = p / ps;
    for (int i = 0; i < 4; i++) if ((size_t)order[i] == pg) return (size_t)i * ps + p % ps;
    abort();
}
// 跨对象别名：P 为物理池，V 按乱序页映射同一批物理页（任何跨页绑定在物理池都不连续）。
// 覆盖：跨提交排空（X1..X5、多帧链 P1-F、S5 P1-G、E/F 候选+CPU）、同提交具名拒收（A1/A2/RC）、
// 排空超时拒收、锁外落地等待（P1-H），以及随机差分模型（0 错误）。
static void cross_object_alias(int mode) {
    extern int rp_buf_alias_set(uint64_t, uint64_t, uint64_t);
    const size_t N = 4 * ps, pi = 260, vi = ps + 260;
    const int order[4] = {2, 0, 3, 1};
    const unsigned C = NVN_GPU_LAND_POOL_TBUF, D = NVN_GPU_LAND_OTHER;
    char nm[48];
    snprintf(nm, sizeof nm, "/s2a_tbuf_xo_%d_%d", (int)getpid(), mode);
    int fd = shm_open(nm, O_RDWR | O_CREAT | O_EXCL, 0600);
    shm_unlink(nm);
    if (fd < 0 || ftruncate(fd, (off_t)N)) { failures++; if (fd >= 0) close(fd); return; }
    uint8_t *saved_pool = pool;
    fence_wait_hook = xo_q_drain_to;
    // 1) X1..X5：跨提交排空保证 P → V 与 V → V 逐字节一致。
    for (int first = 0; first < 2; first++) for (int sc = 0; sc < 5; sc++) {
        uint8_t *P = mmap(NULL, N, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        uint8_t *V = mmap(NULL, N, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0);
        CHECK(P != MAP_FAILED && V != MAP_FAILED);
        for (int k = 0; k < 4; k++)
            CHECK(mmap(V + (size_t)k * ps, ps, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fd, (off_t)((size_t)order[k] * ps)) != MAP_FAILED);
        pool = P; alias_pool = V; xo_q_reset();
        memset(P, 0x17, N);
        if (tracked) nvn_dirty_add_range(P, N);
        for (int k = 0; k < 4; k++)
            CHECK(rp_buf_alias_set((uintptr_t)V + (uint64_t)k * ps, ps, (uintptr_t)P + (uint64_t)order[k] * ps));
        nvn_gpu_buf bp = NULL, bv = NULL; uint64_t op = 0, ov = 0;
        CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 256, 64, &bp, &op) && bp);
        uint64_t kp = 0, kv = 0, kc = 0; int mp_m = 0, mv_m = 0;
        uint64_t a = rp_buf_gpu_write_note_source((uintptr_t)P + 256, 64, 64, &kp, &mp_m, first ? C : D);
        CHECK(a && kp == (uintptr_t)P && !mp_m);
        xo_q_push(kp, a, serial);
        memset(nvn_gpu_buf_cpu(bp) + op, 0x91, 64);
        seal(serial); serial++;
        CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
        uint8_t *mv = nvn_gpu_buf_cpu(bv) + ov;
        CHECK(mv[vi] == 0x91);
        uint64_t b = 0;
        if (sc == 4) b = rp_buf_gpu_write_note_source((uintptr_t)V + ps - 4, 4 + 256 + 64, 4 + 256 + 64, &kv, &mv_m, D);
        else if (sc != 3) b = rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &kv, &mv_m, C);
        if (b && !mv_m) xo_q_push(kv, b, serial);
        if (sc == 0 || sc == 2 || sc == 4) mv[vi] = 0x42;
        seal(serial); serial++;
        xo_q_drain_to(serial - 2);
        CHECK(P[pi] == 0x91);
        const int fin = sc == 1 || sc == 3 ? 0x17 : 0x42;
        if (sc == 1 || sc == 3) V[vi] = 0x17;
        if (sc == 2) {
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            mv = nvn_gpu_buf_cpu(bv) + ov;
            CHECK(mv[vi] == 0x42);
            uint64_t c = rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &kc, &mv_m, C);
            CHECK(c);
            if (c && !mv_m) xo_q_push(kc, c, serial);
            seal(serial); serial++;
        }
        xo_q_drain_to(serial - 1);
        CHECK(P[pi] == fin);
        CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
        CHECK(nvn_gpu_buf_cpu(bv)[ov + vi] == fin);
        seal(serial); serial++; completed = serial - 1;
        CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes);
        rp_buf_reset();
        if (tracked) nvn_dirty_remove_range(P);
        munmap(P, N); munmap(V, N);
    }
    // 2) 多帧链（P1-F）、P/V 交替（P1-G S5）、P 候选在途+CPU写+V 派发（P1-E）、跨对象 CPU ABA，
    //    同提交跨对象冲突具名拒收（A1/A2/RC）、排空超时拒收，同提交切段，以及部分候选合并/排空置旧/非 4 字节切段。
    for (int adv = 0; adv < 11; adv++) {
        uint8_t *P = mmap(NULL, N, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        uint8_t *V = mmap(NULL, N, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0);
        CHECK(P != MAP_FAILED && V != MAP_FAILED);
        for (int k = 0; k < 4; k++)
            CHECK(mmap(V + (size_t)k * ps, ps, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fd, (off_t)((size_t)order[k] * ps)) != MAP_FAILED);
        pool = P; alias_pool = V; xo_q_reset();
        memset(P, 0x17, N);
        if (tracked) nvn_dirty_add_range(P, N);
        for (int k = 0; k < 4; k++)
            CHECK(rp_buf_alias_set((uintptr_t)V + (uint64_t)k * ps, ps, (uintptr_t)P + (uint64_t)order[k] * ps));
        nvn_gpu_buf bp = NULL, bv = NULL; uint64_t op = 0, ov = 0, k1 = 0, k2 = 0, k3 = 0; int m1 = 0, m2 = 0, m3 = 0;
        int want = 0x91;
        if (adv == 0 || adv == 1) {
            // 同提交 A1/A2：P 已登记后，同提交 V 候选必须具名拒收（不污染 P 结果）。
            int rej0 = xobj_rejects;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 256, 64, &bp, &op) && bp);
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            uint64_t a = rp_buf_gpu_write_note_source((uintptr_t)P + 256, 64, 64, &k1, &m1, adv ? D : C);
            CHECK(a); xo_q_push(k1, a, serial);
            uint64_t b = rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &k2, &m2, C);
            CHECK(!b && xobj_rejects == rej0 + 1);
            nvn_gpu_buf_cpu(bp)[op + 4] = 0x91;
            seal(serial); serial++; xo_q_drain_to(serial - 1);
        } else if (adv == 2 || adv == 3) {
            // P1-F 多帧链：V 候选 → P 写 0x91 → V 连续 4 帧候选，每帧输入与终值都是 0x91。
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            uint64_t v1 = rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &k1, &m1, C);
            CHECK(v1); xo_q_push(k1, v1, serial); seal(serial); serial++;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 256, 64, &bp, &op) && bp);
            uint64_t d = rp_buf_gpu_write_note_source((uintptr_t)P + 256, 64, 64, &k2, &m2, adv == 3 ? D : C);
            CHECK(d); xo_q_push(k2, d, serial); nvn_gpu_buf_cpu(bp)[op + 4] = 0x91; seal(serial); serial++;
            for (int f = 0; f < 4; f++) {
                CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
                uint64_t vf = rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &k3, &m3, C);
                CHECK(vf && nvn_gpu_buf_cpu(bv)[ov + vi] == 0x91);
                xo_q_push(k3, vf, serial); seal(serial); serial++;
            }
            xo_q_drain_to(serial - 1);
        } else if (adv == 4) {
            // RC 同提交：P 确定写 → V 候选拒收 → P 第二笔写 0x92。
            int rej0 = xobj_rejects;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 256, 64, &bp, &op) && bp);
            uint64_t d = rp_buf_gpu_write_note_source((uintptr_t)P + 256, 64, 64, &k1, &m1, D);
            CHECK(d); xo_q_push(k1, d, serial); nvn_gpu_buf_cpu(bp)[op + 4] = 0x91;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            CHECK(!rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &k2, &m2, C) && xobj_rejects == rej0 + 1);
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 256, 64, &bp, &op) && bp);
            uint64_t d2 = rp_buf_gpu_write_note_source((uintptr_t)P + 256, 64, 64, &k3, &m3, D);
            CHECK(d2); if (!m3) xo_q_push(k3, d2, serial);
            nvn_gpu_buf_cpu(bp)[op + 4] = 0x92; want = 0x92;
            seal(serial); serial++; xo_q_drain_to(serial - 1);
        } else if (adv == 5) {
            // P1-E：P 候选在途未碰该字节，CPU 改写 0xc1，V 派发输入与终值均为 0xc1。
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P, N, &bp, &op) && bp);
            uint64_t a = rp_buf_gpu_write_note_source((uintptr_t)P, N, N, &k1, &m1, C);
            CHECK(a); xo_q_push(k1, a, serial); seal(serial); serial++;
            P[pi] = 0xc1; want = 0xc1;
            if (!tracked) buf_invalidate_written((uintptr_t)P + pi, 1);
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            uint8_t *mv = nvn_gpu_buf_cpu(bv) + ov;
            CHECK(mv[vi] == 0xc1);
            uint64_t b = rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &k2, &m2, C);
            CHECK(b && mv[vi] == 0xc1); xo_q_push(k2, b, serial);
            seal(serial); serial++; xo_q_drain_to(serial - 1);
        } else if (adv == 6) {
            // P1-G (S5) + 跨对象 CPU ABA：P 写 0xb1 → V 写 0xc1 → V 恢复 0x17 → P 写 0x91 → V → P。
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P, N, &bp, &op) && bp);
            uint64_t a = rp_buf_gpu_write_note_source((uintptr_t)P, N, N, &k1, &m1, C);
            CHECK(a); xo_q_push(k1, a, serial); nvn_gpu_buf_cpu(bp)[op + pi] = 0xb1; seal(serial); serial++;
            P[pi] = 0xc1;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            uint64_t b = rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &k2, &m2, C);
            CHECK(b); xo_q_push(k2, b, serial); seal(serial); serial++;
            P[pi] = 0x17;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            uint64_t c = rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &k3, &m3, C);
            CHECK(c); xo_q_push(k3, c, serial); seal(serial); serial++;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P, N, &bp, &op) && bp);
            CHECK(nvn_gpu_buf_cpu(bp)[op + pi] == 0x17);
            uint64_t p2 = rp_buf_gpu_write_note_source((uintptr_t)P, N, N, &k1, &m1, C);
            CHECK(p2); xo_q_push(k1, p2, serial); nvn_gpu_buf_cpu(bp)[op + pi] = 0x91; seal(serial); serial++;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            uint64_t v2 = rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &k2, &m2, C);
            CHECK(v2 && nvn_gpu_buf_cpu(bv)[ov + vi] == 0x91); xo_q_push(k2, v2, serial); seal(serial); serial++;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P, N, &bp, &op) && bp);
            CHECK(nvn_gpu_buf_cpu(bp)[op + pi] == 0x91);
            uint64_t p3 = rp_buf_gpu_write_note_source((uintptr_t)P, N, N, &k3, &m3, C);
            CHECK(p3); xo_q_push(k3, p3, serial); seal(serial); serial++;
            xo_q_drain_to(serial - 1);
        } else if (adv == 7) {
            // 排空超时负对照：无 fence_wait 推进时，跨提交冲突必须具名拒收、不静默破坏。
            fence_wait_hook = NULL;
            int rej0 = xobj_rejects;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 256, 64, &bp, &op) && bp);
            uint64_t a = rp_buf_gpu_write_note_source((uintptr_t)P + 256, 64, 64, &k1, &m1, D);
            CHECK(a); xo_q_push(k1, a, serial); nvn_gpu_buf_cpu(bp)[op + 4] = 0x91;
            seal(serial); serial++;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            CHECK(!rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &k2, &m2, C) && xobj_rejects == rej0 + 1);
            xo_q_drain_to(serial - 1);
            fence_wait_hook = xo_q_drain_to;
        } else if (adv == 8) {
            // 评审第 7 轮：同提交 V 候选写 X=0x42 → P 确定写 A=0x91 → P 整页确定写 Z=0x55（再由 V 重读），
            // 验证 xo_scan 按 id 切段后两侧 GPU 输入与客体终值都不丢失 X=0x42、A=0x91、Z=0x55。
            const size_t x_p = 1024, x_v = xo_virt_of(order, x_p), z_p = 2048;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            uint64_t v1 = rp_buf_gpu_write_note_source((uintptr_t)V, N, N, &k1, &m1, C);
            CHECK(v1); xo_q_push(k1, v1, serial); nvn_gpu_buf_cpu(bv)[ov + x_v] = 0x42;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 256, 64, &bp, &op) && bp);
            uint64_t d1 = rp_buf_gpu_write_note_source((uintptr_t)P + 256, 64, 64, &k2, &m2, D);
            CHECK(d1); xo_q_push(k2, d1, serial); memset(nvn_gpu_buf_cpu(bp) + op, 0x91, 64);
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P, ps, &bp, &op) && bp);
            CHECK(nvn_gpu_buf_cpu(bp)[op + pi] == 0x91 && nvn_gpu_buf_cpu(bp)[op + x_p] == 0x42);
            uint64_t d2 = rp_buf_gpu_write_note_source((uintptr_t)P, ps, ps, &k3, &m3, D);
            CHECK(d2); if (!m3) xo_q_push(k3, d2, serial);
            nvn_gpu_buf_cpu(bp)[op + z_p] = 0x55;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            CHECK(nvn_gpu_buf_cpu(bv)[ov + vi] == 0x91 && nvn_gpu_buf_cpu(bv)[ov + x_v] == 0x42 &&
                  nvn_gpu_buf_cpu(bv)[ov + xo_virt_of(order, z_p)] == 0x55);
            seal(serial); serial++; xo_q_drain_to(serial - 1);
            CHECK(P[x_p] == 0x42 && P[z_p] == 0x55);
        } else if (adv == 9) {
            // 评审第 8 轮阻断 1 + 非 4 字节长度：P 小确定写(id1, 130B) → 部分候选 V(id2) → P 整页确定写不得并进 id1，
            // 随后 P 再绑与 V 重读均保留 X=0x99 与 Z=0x55。
            const size_t v0 = ps + 512, vn = 2 * ps - 512;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 64, 130, &bp, &op) && bp);
            uint64_t d0 = rp_buf_gpu_write_note_source((uintptr_t)P + 64, 130, 130, &k1, &m1, D);
            CHECK(d0); xo_q_push(k1, d0, serial); memset(nvn_gpu_buf_cpu(bp) + op, 0x91, 130);
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V + v0, vn, &bv, &ov) && bv);
            uint64_t v1 = rp_buf_gpu_write_note_source((uintptr_t)V + v0, vn, vn, &k2, &m2, C);
            CHECK(v1); xo_q_push(k2, v1, serial); nvn_gpu_buf_cpu(bv)[ov + 1024 - 512] = 0x42;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P, ps, &bp, &op) && bp);
            CHECK(nvn_gpu_buf_cpu(bp)[op + 1024] == 0x42);
            uint64_t d1 = rp_buf_gpu_write_note_source((uintptr_t)P, ps, ps, &k3, &m3, D);
            CHECK(d1 && !m3); xo_q_push(k3, d1, serial);
            nvn_gpu_buf_cpu(bp)[op + 1024] = 0x99; nvn_gpu_buf_cpu(bp)[op + 2048] = 0x55;
            // 重复小范围确定写不得把整页登记吸回旧 id 而与 V 候选倒序。
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 64, 130, &bp, &op) && bp);
            uint64_t kr = 0; int mr = 0;
            uint64_t dr = rp_buf_gpu_write_note_source((uintptr_t)P + 64, 130, 130, &kr, &mr, D);
            CHECK(dr && (!mr || dr > v1)); if (!mr) xo_q_push(kr, dr, serial); memset(nvn_gpu_buf_cpu(bp) + op, 0x93, 130);
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P, ps, &bp, &op) && bp);
            CHECK(nvn_gpu_buf_cpu(bp)[op + 1024] == 0x99 && nvn_gpu_buf_cpu(bp)[op + 2048] == 0x55);
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V + v0, vn, &bv, &ov) && bv);
            CHECK(nvn_gpu_buf_cpu(bv)[ov + 1024 - 512] == 0x99 && nvn_gpu_buf_cpu(bv)[ov + 2048 - 512] == 0x55);
            seal(serial); serial++; xo_q_drain_to(serial - 1);
            want = 0x17; CHECK(P[1024] == 0x99 && P[2048] == 0x55);
        } else {
            // 评审第 8 轮阻断 2：提交 1 部分候选 V 写 X=0x42；提交 2 先读 P 同页候选外字节，再绑 P 整页触发排空，
            // 落地必须将 P 对应页置旧，使 GPU 输入与最终客体均为 0x42。
            const size_t v0 = ps + 512, vn = 2 * ps - 512;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V + v0, vn, &bv, &ov) && bv);
            uint64_t v1 = rp_buf_gpu_write_note_source((uintptr_t)V + v0, vn, vn, &k1, &m1, C);
            CHECK(v1); xo_q_push(k1, v1, serial); nvn_gpu_buf_cpu(bv)[ov + 1024 - 512] = 0x42;
            seal(serial); serial++;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 64, 64, &bp, &op) && bp);
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P, ps, &bp, &op) && bp);
            CHECK(nvn_gpu_buf_cpu(bp)[op + 1024] == 0x42);
            uint64_t d1 = rp_buf_gpu_write_note_source((uintptr_t)P, ps, ps, &k2, &m2, D);
            CHECK(d1); xo_q_push(k2, d1, serial); nvn_gpu_buf_cpu(bp)[op + 2048] = 0x55;
            seal(serial); serial++; xo_q_drain_to(serial - 1);
            want = 0x17; CHECK(P[1024] == 0x42 && P[2048] == 0x55);
        }
        CHECK(P[pi] == want && !rp_buf_gpu_unlanded() && !g_tbuf_bytes);
        rp_buf_reset();
        if (tracked) nvn_dirty_remove_range(P);
        munmap(P, N); munmap(V, N);
        completed = serial++;
    }
    // 3) 跨对象锁外落地等待（含 P1-H）：P 确定写正在锁外拷贝时，V 登记候选必须等它落完再取 cpu 副本。
    if (mode == 0) {
        fence_wait_hook = NULL;
        uint8_t *P = mmap(NULL, N, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        uint8_t *V = mmap(NULL, N, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0);
        CHECK(P != MAP_FAILED && V != MAP_FAILED);
        for (int k = 0; k < 4; k++)
            CHECK(mmap(V + (size_t)k * ps, ps, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fd, (off_t)((size_t)order[k] * ps)) != MAP_FAILED);
        pool = P; alias_pool = V;
        memset(P, 0x17, N);
        for (int k = 0; k < 4; k++)
            CHECK(rp_buf_alias_set((uintptr_t)V + (uint64_t)k * ps, ps, (uintptr_t)P + (uint64_t)order[k] * ps));
        nvn_gpu_buf bp = NULL, bv = NULL; uint64_t op = 0, ov = 0, kp = 0; int mp_m = 0;
        CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P + 256, 64, &bp, &op) && bp);
        uint64_t a = rp_buf_gpu_write_note_source((uintptr_t)P + 256, 64, 64, &kp, &mp_m, D);
        CHECK(a);
        memset(nvn_gpu_buf_cpu(bp) + op, 0x91, 64);
        serial++;
        CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
        CHECK(nvn_gpu_buf_cpu(bv)[ov + vi] == 0x91);
        pthread_mutex_lock(&wait_mu);
        wait_arm = 1; wait_entered = 0; wait_release = 0;
        pthread_mutex_unlock(&wait_mu);
        struct xo_wait_arg la = {.key = kp, .id = a}, na = {.addr = V, .len = N};
        pthread_t tl, tn;
        CHECK(!pthread_create(&tl, NULL, xo_land_thread, &la));
        pthread_mutex_lock(&wait_mu);
        while (!wait_entered) pthread_cond_wait(&wait_cv, &wait_mu);
        pthread_mutex_unlock(&wait_mu);
        CHECK(!pthread_create(&tn, NULL, xo_note_thread, &na));
        usleep(20000);
        CHECK(!__atomic_load_n(&na.done, __ATOMIC_ACQUIRE));
        pthread_mutex_lock(&wait_mu);
        wait_release = 1;
        pthread_cond_broadcast(&wait_cv);
        pthread_mutex_unlock(&wait_mu);
        pthread_join(tl, NULL);
        pthread_join(tn, NULL);
        CHECK(na.out_id && P[pi] == 0x91);
        seal(serial); serial++;
        V[vi] = 0x17;
        completed = serial - 1;
        rp_buf_gpu_write_land((uintptr_t)V, na.out_id, 1);
        CHECK(P[pi] == 0x17 && !rp_buf_gpu_unlanded() && !g_tbuf_bytes);
        rp_buf_reset();
        munmap(P, N); munmap(V, N);
        fence_wait_hook = xo_q_drain_to;
    }
    // 4) 跨对象随机差分模型（3 配置 × 每档 100 轮）：每个物理字节唯一归属 P / V / CPU，
    //    跨提交由 fence_wait 自动排空、同提交冲突具名拒收跳过，全部落地后客体与两侧镜像 0 错。
    for (int cfg = 0; cfg < 3; cfg++) {
        const int two_side = cfg >= 1, allow_def = cfg == 2;
        for (int iter = 0; iter < 100; iter++) {
            xo_rs = ((uint64_t)(cfg * 1000 + mode * 300 + iter) + 1) * 0x9E3779B97F4A7C15ull + 1;
            for (int i = 0; i < 4; i++) xo_rnd(2);
            uint8_t *P = mmap(NULL, N, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
            uint8_t *V = mmap(NULL, N, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0);
            CHECK(P != MAP_FAILED && V != MAP_FAILED);
            for (int k = 0; k < 4; k++)
                CHECK(mmap(V + (size_t)k * ps, ps, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fd, (off_t)((size_t)order[k] * ps)) != MAP_FAILED);
            pool = P; alias_pool = V; xo_q_reset();
            memset(P, 0x17, N);
            if (tracked) nvn_dirty_add_range(P, N);
            for (int k = 0; k < 4; k++)
                CHECK(rp_buf_alias_set((uintptr_t)V + (uint64_t)k * ps, ps, (uintptr_t)P + (uint64_t)order[k] * ps));
            enum { FK = 24 };
            uint8_t want_b[FK]; memset(want_b, 0x17, FK);
            uint64_t wide_def_sub[4] = {0};   // 宽确定写覆盖整页；在途期间客体不向同页发起非法 CPU-GPU 竞态写
            const int frames = 4 + (int)xo_rnd(5);
            for (int f = 0; f < frames; f++) {
                for (int k = 2; k < FK; k += 3) if (wide_def_sub[k & 3] <= completed && !xo_rnd(4)) {
                    const size_t p_off = (size_t)(k & 3) * ps + 256 + (size_t)k * 5;
                    P[p_off] = want_b[k] = (uint8_t)xo_rnd(256);
                }
                const int nd = 1 + (int)xo_rnd(2);
                for (int d = 0; d < nd; d++) {
                    const int side = two_side ? (int)xo_rnd(2) : 1;
                    uint8_t *base = side ? V : P;
                    const int def = !side && allow_def && xo_rnd(2);
                    size_t off = 0, n = N; int only = -1, wide = 0;
                    if (def) {
                        only = 3 * (int)xo_rnd(FK / 3);
                        const size_t p_off = (size_t)(only & 3) * ps + 256 + (size_t)only * 5;
                        wide = (int)xo_rnd(2);
                        if (wide) { off = (size_t)(only & 3) * ps; n = ps; }   // 宽确定写：绑整页只写一字节
                        else { off = p_off & ~(size_t)3; n = 4; }
                    } else if (allow_def && xo_rnd(2)) {
                        // 部分范围候选：只覆盖对象的子段，触发同页近邻解析、合并登记号与跨对象切段。
                        off = (size_t)xo_rnd((uint32_t)(N / 64)) * 64;
                        n = (size_t)(1 + xo_rnd((uint32_t)((N - off) / 64))) * 64;
                    }
                    nvn_gpu_buf hb = NULL; uint64_t ho = 0;
                    CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)base + off, n, &hb, &ho) && hb);
                    uint8_t *m = nvn_gpu_buf_cpu(hb) + ho;
                    for (int k = 0; k < FK; k++) {
                        const size_t p_off = (size_t)(k & 3) * ps + 256 + (size_t)k * 5;
                        const size_t a_off = side ? xo_virt_of(order, p_off) : p_off;
                        if (a_off >= off && a_off < off + n) CHECK(m[a_off - off] == want_b[k]);
                    }
                    uint64_t rk = 0; int mg = 0;
                    uint64_t rid = rp_buf_gpu_write_note_source((uintptr_t)base + off, n, n, &rk, &mg, def ? D : C);
                    if (!rid) continue;   // 同提交跨对象冲突已具名拒收并跳过派发
                    if (wide) wide_def_sub[only & 3] = serial;
                    if (!mg) xo_q_push(rk, rid, serial);
                    if (def) {
                        const size_t p_off = (size_t)(only & 3) * ps + 256 + (size_t)only * 5;
                        m[p_off - off] = want_b[only] = (uint8_t)xo_rnd(256);
                    } else {
                        for (int k = side; k < FK; k += 3) if (!xo_rnd(5)) {
                            const size_t p_off = (size_t)(k & 3) * ps + 256 + (size_t)k * 5;
                            const size_t a_off = side ? xo_virt_of(order, p_off) : p_off;
                            if (a_off < off || a_off >= off + n) continue;
                            m[a_off - off] = want_b[k] = (uint8_t)xo_rnd(256);
                        }
                    }
                }
                seal(serial); serial++;
                const uint64_t lag = xo_rnd(3);
                if (serial - 1 > lag) xo_q_drain_to(serial - 1 - lag);
            }
            xo_q_drain_to(serial - 1);
            for (int k = 0; k < FK; k++) {
                const size_t p_off = (size_t)(k & 3) * ps + 256 + (size_t)k * 5;
                CHECK(P[p_off] == want_b[k]);
            }
            CHECK(!rp_buf_gpu_unlanded() && !g_tbuf_bytes);
            nvn_gpu_buf bp = NULL, bv = NULL; uint64_t op = 0, ov = 0;
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)P, N, &bp, &op) && bp);
            CHECK(rp_buf_resolve(rp_xfer_cmd(NULL), (uintptr_t)V, N, &bv, &ov) && bv);
            for (int k = 0; k < FK; k++) {
                const size_t p_off = (size_t)(k & 3) * ps + 256 + (size_t)k * 5;
                CHECK(nvn_gpu_buf_cpu(bp)[op + p_off] == P[p_off] &&
                      nvn_gpu_buf_cpu(bv)[ov + xo_virt_of(order, p_off)] == P[p_off]);
            }
            rp_buf_reset();
            if (tracked) nvn_dirty_remove_range(P);
            munmap(P, N); munmap(V, N);
            completed = serial++;
        }
    }
    fence_wait_hook = NULL;
    pool = saved_pool; alias_pool = NULL;
    close(fd);
    completed = serial++;
}
int main(void) {
    struct sigaction sa = {0};
    sa.sa_sigaction = on_signal; sa.sa_flags = SA_SIGINFO;
    if (sigaction(SIGBUS, &sa, NULL) || sigaction(SIGSEGV, &sa, NULL)) return 2;
    ps = nvn_dirty_page_size();
    pool = mmap(NULL, 4 * ps, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (pool == MAP_FAILED) return 2;
    for (tracked = 1; tracked >= 0; tracked--) {
        int before = failures;
        for (int i = TWO_BUFFERS; i <= ORDINARY; i++) run((enum scenario)i);
        printf("pool TBUF tracked=%d cases=6 failures=%d\n", tracked, failures - before);
    }
    const char *names[] = {"live", "every-frame", "cpu-gpu", "same-submit", "ordered-chain",
                           "mixed", "mixed-land", "no-echo", "fence-done", "land-before-upload"};
    for (int mode = 0; mode < 3; mode++) {
        tracked = mode != 0;
        CHECK(nvn_dirty_log_configure(mode == 2));
        ordered_before_note(mode, 0);
        ordered_before_note(mode, 1);
        cpu_aba(mode);
        ordered_final(mode, 0x42);
        ordered_final(mode, 0x17);
        for (int staged = 0; staged <= 1; staged++) {
            definite_then_tbuf(mode, staged, 0x42);
            definite_then_tbuf(mode, staged, 0x91);
            definite_then_tbuf(mode, staged, 0x17);
        }
        for (recheck = 0; recheck <= 1; recheck++) {
            definite_after_copy(mode, 0);
            definite_after_copy(mode, 1);
        }
        first_after_definite(mode);
        cross_object_alias(mode);
        for (int i = LIVE_REREAD; i <= LAND_BEFORE_UPLOAD; i++) {
            int before = failures;
            in_flight((enum flight)i);
            printf("flight tracked=%d log=%d case=%s failures=%d\n", tracked, mode == 2, names[i], failures - before);
        }
    }
    tracked = 0;
    ordered_and_cleanup();
    CHECK(!live_buffers && missing_readbacks == 1);
    printf("%s t_pool_tbuf_land：整池存储纹素写回、有序上传与跨对象别名（失败 %d）\n", failures ? "✗" : "✓", failures);
    nvn_dirty_reset_session();
    munmap(pool, 4 * ps);
    return failures != 0;
}
