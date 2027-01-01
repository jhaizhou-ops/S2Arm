// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 保留旧快照，按独立槽表核对后继、反馈和实际传给 vkUpdateDescriptorSets 的写入。
#include "backend_vulkan.c"

enum { SLOTS = 33068, VIEWS = 19 };
static struct nvn_gpu_tex_s tex[VIEWS];
static struct nvn_gpu_view_s views[VIEWS];
static nvn_gpu_pool_item items[SLOTS];
static struct nvn_gpu_cmd_s cmd;
static struct prs_use use;
static VkImageView written[SLOTS + 1];
static unsigned writes, checks;
static int pages;

// 在取第二张改动页、建索引时分别模拟一次内存不足，核对部分引用归还和连续表回退。
static size_t fail_size;
static int skip_alloc;
void *__real_malloc(size_t n);
void *__wrap_malloc(size_t n) {
    if (n == fail_size && n && !skip_alloc--) { fail_size = 0; return NULL; }
    return __real_malloc(n);
}
#define CHECK(test) do { checks++; if (!(test)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #test); exit(1); } } while (0)

int nvn_plat_flag(const char *name, int def) {
    return strcmp(name, "nvk_pool_pages") || pages < 0 ? def : pages;
}
void nvn_plat_log(int level, const char *cls, const char *text) {}
const char *nvn_plat_dir(int which) { return NULL; }
void nvn_plat_safepoint(void) {}

static VKAPI_ATTR void VKAPI_CALL capture(VkDevice device, uint32_t n, const VkWriteDescriptorSet *w,
                                         uint32_t nc, const VkCopyDescriptorSet *copies) {
    CHECK(n && !nc);
    for (uint32_t i = 0; i < n; i++) {
        CHECK(w[i].descriptorType == VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE && w[i].dstBinding == 0);
        CHECK(w[i].descriptorCount && w[i].dstArrayElement + w[i].descriptorCount <= SLOTS + 1);
        for (uint32_t j = 0; j < w[i].descriptorCount; j++) {
            const VkDescriptorImageInfo *d = &w[i].pImageInfo[j];
            CHECK(!d->sampler && d->imageLayout == VK_IMAGE_LAYOUT_GENERAL);
            written[w[i].dstArrayElement + j] = d->imageView;
            writes++;
        }
    }
}

static nvn_gpu_pool_patch change(uint32_t slot, unsigned id) {
    nvn_gpu_pool_patch p = {.index = slot};
    if (id) p.item = (nvn_gpu_pool_item){.state = NVN_GPU_POOL_READY, .resource.view = &views[id]};
    return p;
}

static nvn_gpu_pool_table update(nvn_gpu_pool_table old, nvn_gpu_pool_patch *p, unsigned n) {
    nvn_gpu_pool_table next = NULL;
    nvn_gpu_err err = {0};
    CHECK(nvn_gpu_ok(nvn_gpu_pool_update(old, p, n, &next, &err)) && next);
    return next;
}

static void verify(nvn_gpu_pool_table t, const uint8_t *want) {
    int seen[VIEWS] = {0};
    uint32_t unique = 0;
    for (uint32_t i = 0; i <= SLOTS; i++) {
        int id = want[i];
        CHECK(nvn_gpu_pool_texture_at(t, i) == (id ? views[id].tex : NULL));
        if (!seen[id]++) CHECK(nvn_gpu_pool_access_view(t, unique++) == &views[id]);
    }
    CHECK(!nvn_gpu_pool_access_view(t, unique));
    for (int id = 0; id < VIEWS; id++) {
        unsigned mask = 0, actual = 0;
        for (int j = 0; j < VIEWS; j++)
            if (seen[j] && views[j].tex == &tex[id]) mask |= 1u << j;
        CHECK(nvn_gpu_pool_has_texture(t, &tex[id]) == !!mask);
        for (uint32_t k = pool_img_first(t, (uintptr_t)tex[id].image); k != UINT32_MAX; k = t->unext[k]) {
            int j = (int)((nvn_gpu_view)t->uviews[k] - views);
            CHECK(j >= 0 && j < VIEWS && !(actual & (1u << j)));
            actual |= 1u << j;
        }
        CHECK(actual == mask);
    }
}

static void descriptors(nvn_gpu_pool_table t, const uint8_t *want, uint32_t n, uint64_t from) {
    const uint32_t idx[NVK_NSET] = {0};
    cmd.pool_binds[NVN_GPU_SH_CS][0] = t;
    writes = 0;
    if (from || n < SLOTS + 1) {
        use.nfrom = from != 0;
        use.from[0] = from;
        pool_write_delta(&cmd, cmd.pipe, 1, 1, idx);
    } else {
        memset(written, 0, sizeof written);
        CHECK(pool_write_sets(&cmd, cmd.pipe, 1, 1, 0));
    }
    CHECK(writes == n);
    for (unsigned i = 0; i <= SLOTS; i++) {
        VkImageView expected = views[want[i]].view;
        if (cmd.feedback && cmd.feedback->source == &views[want[i]]) expected = cmd.feedback->view;
        CHECK(written[i] == expected);
    }
}

int main(void) {
    g.dev = pool_test_fake_dev();
    CHECK(g.dev);
    g.dev->descriptor_indexing_enabled = g_open = 1;
    cmd.pipe = pool_test_make_pipe(SLOTS + 1);
    CHECK(cmd.pipe);
    cmd.prs_use = &use;
    cmd.pipe->dlay[0]->b[0].count = SLOTS + 1;
    r_vkUpdateDescriptorSets = capture;
    for (unsigned i = 0; i < VIEWS; i++) {
        tex[i].image = (VkImage)(uintptr_t)(i + 1);
        tex[i].usage = VK_IMAGE_USAGE_SAMPLED_BIT;
        views[i].tex = &tex[i == 3 ? 2 : i];   // 2、3 同图不同视图
        views[i].view = (VkImageView)(uintptr_t)(i + 1);
        views[i].nvn_format = NVN_FORMAT_R32UI;
        view_link_locked(&g, &views[i]);
    }
    static uint8_t a[SLOTS + 1], b[SLOTS + 1];
    a[0] = 1; a[64] = 3; a[4096] = 4; a[SLOTS - 1] = 2;
    for (unsigned i = 0; i < SLOTS; i++) items[i] = change(i, a[i]).item;
    const nvn_gpu_pool_desc d = {.kind = NVN_GPU_POOL_IMAGE, .count = SLOTS, .items = items, .dummy.view = views};
    nvn_gpu_pool_table root = NULL;
    nvn_gpu_err err = {0};
    CHECK(nvn_gpu_ok(nvn_gpu_pool_create(&d, &root, &err)));
    nvn_gpu_pool_patch first = change(62, 2);
    // 开关没写时按设备定：没命中 G2 策略的设备仍是连续表。
    pages = -1;
    for (int g2 = 0; g2 < 2; g2++) {
        g.g2_replay = g2;
        nvn_gpu_pool_table t = update(root, &first, 1);
        CHECK(!!t->pages == g2 && !!t->objects == !g2);
        nvn_gpu_pool_release(t);
    }
    g.g2_replay = 0;
    pages = 1;
    nvn_gpu_pool_table old = update(root, &first, 1);
    nvn_gpu_pool_release(root);
    a[62] = 2;
    verify(old, a);
    CHECK(update(old, &first, 1) == old);
    CHECK(nvn_gpu_ok(nvn_gpu_pool_bind(&cmd, NVN_GPU_SH_CS, 0, old, &err)));
    descriptors(old, a, SLOTS + 1, 0);
    nvn_gpu_pool_patch cross[] = {change(63, 2), change(64, 0), change(65, 3), change(SLOTS - 1, 0)};
    nvn_gpu_pool_table next = update(old, cross, 4);
    CHECK(next != old && next->parent_uid == old->uid);
    CHECK(views[4].refs == 1);   // 未改到的页不逐槽再取一份引用
    memcpy(b, a, sizeof b);
    b[63] = 2; b[64] = 0; b[65] = 3; b[SLOTS - 1] = 0;
    for (int fail = 0; fail < 2; fail++) {
        pool_blk_drain_locked();
        skip_alloc = fail ? 0 : 1;
        fail_size = fail ? 16 * sizeof(uint64_t) : sizeof(struct pool_image_page);
        nvn_gpu_pool_table fallback = update(old, cross, 4);
        CHECK(!fail_size && fallback->objects && fallback->images);
        verify(fallback, b);
        nvn_gpu_pool_release(fallback);
        CHECK(views[4].refs == 1);
    }
    nvn_gpu_pool_release(old);   // 旧段已绑定，调用方先放掉旧表
    CHECK(nvn_gpu_vk_test_pool_live(old));
    char log[MH_LINE * 2];
    g.texs = &tex[4]; tex[4].refs = tex[4].released = 1;
    for (int i = 0; i < VIEWS; i++) tex[i].ma_grp = 0xff;
    for (int i = 0; i < 2; i++) {
        CHECK(ma_holders_report_locked(log, 2) == 2);
        CHECK(views[4].ma_pool == 1 && strstr(log + MH_LINE, "pool-tables live 1 released 1"));
    }
    g.texs = NULL; tex[4].refs = tex[4].released = 0;
    verify(old, a); verify(next, b);
    descriptors(next, b, 4, 0);
    struct feedback_copy fb = {.source = &views[2], .view = (VkImageView)(uintptr_t)777};
    cmd.feedback = &fb; cmd.feedback_sets = 1;
    descriptors(next, b, SLOTS + 1, 0);
    struct prs_plan plan;
    CHECK(prs_plan(&cmd, cmd.pipe, 1, 1, &plan) && plan.n == 2);
    CHECK(plan.e[0].idx == 62 && plan.e[1].idx == 63 && plan.e[1].canon.imageView == views[2].view);
    cmd.feedback = NULL; cmd.feedback_sets = 0;
    nvn_gpu_pool_patch bad[] = {change(1, 3), change(1, 2)};
    nvn_gpu_pool_table out = next;
    CHECK(!nvn_gpu_ok(nvn_gpu_pool_update(next, bad, 2, &out, &err)) && !out);
    bad[1].index = 2; bad[1].item.state = NVN_GPU_POOL_UNAVAILABLE;
    CHECK(!nvn_gpu_ok(nvn_gpu_pool_update(next, bad, 2, &out, &err)) && !out);
    descriptors(old, a, SLOTS + 1, 0);
    pages = 0;
    nvn_gpu_pool_patch last = change(0, 5);
    nvn_gpu_pool_table flat = update(next, &last, 1);
    b[0] = 5;
    verify(flat, b);
    descriptors(flat, b, 5, old->uid);
    b[0] = 1;
    descriptors(next, b, SLOTS + 1, UINT64_MAX);   // 链断，整表写到表尾
    pool_test_drop_cmd_ref(&cmd, old);
    CHECK(!nvn_gpu_vk_test_pool_live(old));
    cmd.pool_binds[NVN_GPU_SH_CS][0] = NULL;
    nvn_gpu_pool_release(next);
    nvn_gpu_pool_release(flat);

    // 首 2 页没有占位，另有 80 处孤立改动，强制分批发出增量写。跨版本重复改同一槽只写最后的值。
    for (unsigned i = 0; i < SLOTS; i++) {
        a[i] = i < 128 ? 1 + i % (VIEWS - 1) : 0;
        items[i] = change(i, a[i]).item;
    }
    CHECK(nvn_gpu_ok(nvn_gpu_pool_create(&d, &root, &err)));
    descriptors(root, a, SLOTS + 1, 0);
    nvn_gpu_pool_patch batch[80];
    for (unsigned i = 0; i < 80; i++) {
        unsigned j = 128 + 2 * i;
        a[j] = 1 + i % (VIEWS - 1);
        batch[i] = change(j, a[j]);
    }
    pages = 1;
    old = update(root, batch, 80);
    verify(old, a);
    descriptors(old, a, 80, 0);
    first = change(128, 0);
    next = update(old, &first, 1);
    a[128] = 0;
    verify(next, a);
    descriptors(next, a, 80, root->uid);
    nvn_gpu_pool_release(root); nvn_gpu_pool_release(old); nvn_gpu_pool_release(next);
    CHECK(!g.pools);
    for (int i = 0; i < VIEWS; i++) {
        CHECK(!views[i].refs);
        view_unlink_locked(&g, &views[i]);
    }
    free(cmd.refs); free(cmd.refseen);
    prs_close(); pool_blk_drain_locked();
    free(cmd.pipe->stage_ents[NVN_GPU_SH_CS]); free(cmd.pipe->dlay[0]); free(cmd.pipe); free(g.dev);
    printf("pool pages: %u checks passed\n", checks);
    return 0;
}
