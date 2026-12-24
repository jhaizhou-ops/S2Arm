// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 在真实待转表和段提交代码上记录 Vulkan 调用。宿主无稀疏设备也强制覆盖两种 opaque 绑定。
#define _POSIX_C_SOURCE 200809L
#ifdef __APPLE__
#include <pthread.h>
#include <time.h>
typedef pthread_mutex_t pthread_spinlock_t;
#define pthread_spin_lock pthread_mutex_lock
#define pthread_spin_unlock pthread_mutex_unlock
extern int pthread_spin_init(pthread_spinlock_t *, int);
extern int pthread_condattr_setclock(pthread_condattr_t *, clockid_t);
extern int pthread_getcpuclockid(pthread_t, clockid_t *);
#endif
#undef _POSIX_C_SOURCE
#include "backend_vulkan.c"
#undef vkAllocateCommandBuffers
#undef vkBeginCommandBuffer
#undef vkEndCommandBuffer
#undef vkCmdPipelineBarrier
#undef vkCmdResetQueryPool
#undef vkQueueBindSparse
#undef vkQueueSubmit
#undef vkDestroySemaphore
#undef vkDestroyFence
#undef vkFreeMemory
#undef vkAllocateMemory

static uintptr_t serial;
static int phase, fail_phase, destroyed, wait_count;
static uint64_t last_timeout;
static VkResult wait_result;
static VkFence last_sent;
static VkSemaphore dependency;
static VkCommandBuffer transition;
static const VkImage image = (VkImage)1;
static const VkCommandBuffer main_cb = (VkCommandBuffer)2;
static int bad;
#define EXPECT(x) do { if (!(x)) { fprintf(stderr, "FAIL sparse core %d: %s\n", __LINE__, #x); bad++; } } while (0)
void nvn_plat_log(int level, const char *cls, const char *msg) {}
void nvn_be_tex_counters(uint64_t *init, uint64_t *rel) { *init = *rel = 0; }
void nvn_tex_sparse_layout(const nvn_texdesc *d, uint32_t tile[4]) {}
static void mem_req(VkDevice d, const VkDeviceImageMemoryRequirements *q, VkMemoryRequirements2 *r) {}
static void img_req(VkDevice d, const VkDeviceImageMemoryRequirements *q, uint32_t *n, VkSparseImageMemoryRequirements2 *r) {}
VkResult vkAllocateMemory(VkDevice d, const VkMemoryAllocateInfo *a, const VkAllocationCallbacks *cb, VkDeviceMemory *m) {
    *m = (VkDeviceMemory)++serial;
    return VK_SUCCESS;
}
void vkFreeMemory(VkDevice d, VkDeviceMemory m, const VkAllocationCallbacks *cb) {}
VkResult vkCreateFence(VkDevice d, const VkFenceCreateInfo *ci, const VkAllocationCallbacks *a, VkFence *f) {
    *f = (VkFence)++serial;
    return VK_SUCCESS;
}
VkResult vkCreateSemaphore(VkDevice d, const VkSemaphoreCreateInfo *ci, const VkAllocationCallbacks *a, VkSemaphore *s) {
    *s = (VkSemaphore)++serial;
    return VK_SUCCESS;
}
void vkDestroyFence(VkDevice d, VkFence f, const VkAllocationCallbacks *a) { destroyed++; }
void vkDestroySemaphore(VkDevice d, VkSemaphore s, const VkAllocationCallbacks *a) { destroyed++; }
VkResult vkWaitForFences(VkDevice d, uint32_t n, const VkFence *f, VkBool32 all, uint64_t timeout) {
    EXPECT(n == 1 && *f == last_sent && timeout <= VK_WAIT_SLICE_NS);
    wait_count++;
    last_timeout = timeout;
    return wait_result;
}
VkResult vkAllocateCommandBuffers(VkDevice d, const VkCommandBufferAllocateInfo *ai, VkCommandBuffer *c) {
    *c = (VkCommandBuffer)++serial;
    return VK_SUCCESS;
}
VkResult vkBeginCommandBuffer(VkCommandBuffer c, const VkCommandBufferBeginInfo *ci) { return VK_SUCCESS; }
VkResult vkEndCommandBuffer(VkCommandBuffer c) { return VK_SUCCESS; }
void vkCmdResetQueryPool(VkCommandBuffer c, VkQueryPool qp, uint32_t first, uint32_t n) { abort(); }
void vkCmdPipelineBarrier(VkCommandBuffer cb, VkPipelineStageFlags src, VkPipelineStageFlags dst,
                          VkDependencyFlags flags, uint32_t nm, const VkMemoryBarrier *m,
                          uint32_t nb, const VkBufferMemoryBarrier *bs, uint32_t ni, const VkImageMemoryBarrier *im) {
    for (uint32_t i = 0; i < ni; i++) if (im[i].image == image) {
        EXPECT(!transition && im[i].oldLayout == VK_IMAGE_LAYOUT_UNDEFINED && im[i].newLayout == VK_IMAGE_LAYOUT_GENERAL);
        transition = cb;
    }
}
// 1 尾部与元数据 → 2 初始布局 → 3 复用页 → 4 主段，每一条边都要真等上一步的信号。
static VkResult step(int next, uint32_t nw, const VkSemaphore *waits, uint32_t ns, const VkSemaphore *signals, VkFence f) {
    EXPECT(next == phase + 1);
    EXPECT(nw == !!dependency && (!nw || *waits == dependency));
    EXPECT(ns == (next != 4) && f);
    if (next == fail_phase) return VK_ERROR_OUT_OF_DEVICE_MEMORY;
    last_sent = f;
    dependency = ns ? *signals : VK_NULL_HANDLE;
    phase = next;
    return VK_SUCCESS;
}
VkResult vkQueueBindSparse(VkQueue q, uint32_t n, const VkBindSparseInfo *bi, VkFence f) {
    EXPECT(n == 1 && bi->imageOpaqueBindCount + bi->imageBindCount == 1);
    if (bi->imageOpaqueBindCount) {
        const VkSparseImageOpaqueMemoryBindInfo *o = bi->pImageOpaqueBinds;
        EXPECT(o->image == image && o->bindCount == 2 && !o->pBinds[0].flags &&
               o->pBinds[1].flags == VK_SPARSE_MEMORY_BIND_METADATA_BIT);
    } else EXPECT(bi->pImageBinds[0].image == image && bi->pImageBinds[0].bindCount == 1);
    return step(bi->imageOpaqueBindCount ? 1 : 3, bi->waitSemaphoreCount, bi->pWaitSemaphores,
                bi->signalSemaphoreCount, bi->pSignalSemaphores, f);
}
VkResult vkQueueSubmit(VkQueue q, uint32_t n, const VkSubmitInfo *si, VkFence f) {
    EXPECT(n == 1 && si->commandBufferCount == 1);
    if (si->waitSemaphoreCount) EXPECT(*si->pWaitDstStageMask == VK_PIPELINE_STAGE_ALL_COMMANDS_BIT);
    int init = si->commandBufferCount && si->pCommandBuffers[0] == transition;
    EXPECT(init || (si->commandBufferCount && si->pCommandBuffers[0] == main_cb));
    return step(init ? 2 : 4, si->waitSemaphoreCount, si->pWaitSemaphores,
                si->signalSemaphoreCount, si->pSignalSemaphores, f);
}
static void check_caps(void) {
    struct s2a_vk_device dev = {.sparse_memory_req=mem_req, .sparse_image_req=img_req};
    dev.properties.limits.sparseAddressSpaceSize = 1ull << 30;
    dev.core_features.sparseBinding = dev.core_features.sparseResidencyImage2D = 1;
    EXPECT(!sp_capable(&dev));
    dev.properties.sparseProperties.residencyNonResidentStrict = VK_TRUE;
    EXPECT(sp_capable(&dev));
}

static void interleave(int fault, int tails) {
    phase = !tails;
    fail_phase = fault;
    wait_count = destroyed = 0;
    dependency = VK_NULL_HANDLE;
    transition = VK_NULL_HANDLE;
    struct sp_image im = {.image=image, .w=256, .h=256, .layers=1, .info={.aliased=1,
        .tile_w=128, .tile_h=128, .miptail_first_lod=1}};
    struct sp_image src = im;
    src.image = (VkImage)3;
    assert(sp_slots(&im) && sp_slots(&src));
    struct sp_shape shape = {.count=2, .req={
        {.formatProperties={.aspectMask=VK_IMAGE_ASPECT_COLOR_BIT}, .imageMipTailSize=SP_PAGE},
        {.formatProperties={.aspectMask=VK_IMAGE_ASPECT_METADATA_BIT}, .imageMipTailSize=SP_PAGE, .imageMipTailOffset=SP_PAGE}}};
    if (tails) assert(sp_tails(&im, &shape));
    struct sp_batch keep = {0};
    nvn_gpu_sparse_tile page = {.share_key=SP_PAGE, .flags=NVN_GPU_SPARSE_KEEP};
    assert(sp_stage(&keep, &src, &page, 1) == NVN_GPU_OK);
    sp_publish(&keep);
    keep.sent_bind = 1;
    sp_discard(&keep);
    sp_free_image(&src);
    static struct nvn_gpu_cmd_s segment, present;
    memset(&segment, 0, sizeof segment);
    memset(&present, 0, sizeof present);
    segment.cb = main_cb;
    segment.segment.sparse = calloc(1, sizeof(struct sp_batch));
    assert(segment.segment.sparse && sp_stage(segment.segment.sparse, &im, &page, 1) == NVN_GPU_OK);
    EXPECT(page.flags == (NVN_GPU_SPARSE_KEEP | NVN_GPU_SPARSE_REUSED));
    struct nvn_gpu_tex_s t = {.sparse=&im, .image=image}, dense = {.image=(VkImage)4};
    assert(newimg_add_locked(&t) && newimg_add_locked(&dense));
    VkCommandBuffer cbs[2];
    EXPECT(submit_cbs(&present, cbs, INIT_PRESENT) == 2);
    EXPECT(!transition && g_newimg_n == 1 && g_newimg[0] == &t && !t.refs && dense.refs == 1);
    EXPECT(present.n_newimg == 1 && present.newimg[0] == &dense);
    free(present.newimg);
    uint32_t n = submit_cbs(&segment, cbs, INIT_SEGMENT);
    EXPECT(n == 2 && !g_newimg_n && transition == segment.init_cb);
    assert(sp_prepare(&segment));
    VkSubmitInfo si = {.sType=VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount=n, .pCommandBuffers=cbs};
    VkResult r = sp_submit(segment.segment.sparse, VK_NULL_HANDLE, &si, (VkFence)5);
    EXPECT(r == (fault ? VK_ERROR_OUT_OF_DEVICE_MEMORY : VK_SUCCESS));
    EXPECT(phase == (fault ? fault-1 : 4));
    if (fault == 4) {
        wait_result = VK_TIMEOUT;
        EXPECT(sp_finish(&segment, 0, UINT64_MAX) == VK_TIMEOUT && last_timeout == VK_WAIT_SLICE_NS);
        EXPECT(!destroyed && segment.segment.sparse && sp.live == (unsigned)(1 + 2*tails));
        g.device_lost = 1;
        EXPECT(sp_finish(&segment, 0, UINT64_MAX) == VK_TIMEOUT && !last_timeout && !destroyed);
        g.device_lost = 0;
        g.stop = 1;
        EXPECT(sp_finish(&segment, 0, UINT64_MAX) == VK_TIMEOUT && !last_timeout && !destroyed);
        g.stop = 0;
        wait_count = 0;
    }
    wait_result = fault == 4 && tails ? VK_ERROR_DEVICE_LOST : VK_SUCCESS;
    EXPECT(sp_finish(&segment, r == VK_SUCCESS, VK_WAIT_SLICE_NS) == VK_SUCCESS);
    EXPECT(g.device_lost == (wait_result == VK_ERROR_DEVICE_LOST));
    g.device_lost = 0;
    EXPECT(segment.init_submitted == (phase >= 2));
    EXPECT(wait_count == (fault > (tails ? 1 : 2)));
    EXPECT(!segment.segment.sparse && !im.recording);
    free(segment.newimg);
    sp_free_image(&im);
    nvn_gpu_sparse_phys_drop(SP_PAGE, 2*SP_PAGE);
    EXPECT(!sp.live);
    sp_reset();
}
int main(void) {
    check_caps();
    for (int tails=0; tails<2; tails++)
        for (int fault=0; fault<=4; fault++)
            if (!fault || fault >= (tails ? 1 : 2)) interleave(fault, tails);
    free(g_newimg);
    printf("sparse core real/sim strict, WSI interleave, init order, prefix failures: %d failures\n", bad);
    return !!bad;
}
