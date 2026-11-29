// Optimal-image-only Vulkan memory suballocation. Caller serializes access.
// All VkDeviceMemory ownership lives here; an image owns only its slice.
#pragma once
#include <stdint.h>
#include <string.h>
#include "nvn_vk_tex_suballoc.h"
#define S2A_TEXPOOL_BYTES (16ull << 20)
#define S2A_TEXPOOL_SMALL (8ull << 20)
struct s2a_vk_tex_allocation {
    VkDeviceMemory memory;
    VkDeviceSize offset, size;
    uint32_t type;
    int block;
};
struct s2a_vk_tex_pool {
    struct s2a_sub_allocator sub;
    VkDeviceMemory memory[S2A_SUB_MAX_BLOCKS];
    uint32_t refs[S2A_SUB_MAX_BLOCKS];
};
static inline VkResult s2a_vk_tex_pool_take(struct s2a_vk_tex_pool *p, VkDevice device,
        VkImage image, const VkMemoryRequirements *req, uint32_t type,
        int allow_pool, int dedicated, struct s2a_vk_tex_allocation *out) {
    memset(out, 0, sizeof *out); out->block = -1;
    if (!req->size || !req->alignment || type == UINT32_MAX ||
        (req->alignment & (req->alignment - 1))) return VK_ERROR_OUT_OF_DEVICE_MEMORY;
    if (allow_pool && !dedicated && req->size <= S2A_TEXPOOL_SMALL && req->alignment <= S2A_TEXPOOL_BYTES) {
        uint64_t offset;
        for (int i = 0; i < S2A_SUB_MAX_BLOCKS; i++) {
            if (p->memory[i] && p->sub.blocks[i].type == type &&
                !s2a_sub_alloc_in(&p->sub, i, req->size, req->alignment, &offset)) {
                p->refs[i]++;
                *out = (struct s2a_vk_tex_allocation){p->memory[i], offset, req->size, type, i};
                return VK_SUCCESS;
            }
        }
        int slot = -1;
        for (int i = 0; i < S2A_SUB_MAX_BLOCKS; i++) if (!p->memory[i]) { slot = i; break; }
        if (slot >= 0) {
            VkMemoryAllocateInfo ai = {0}; ai.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
            ai.allocationSize = S2A_TEXPOOL_BYTES; ai.memoryTypeIndex = type;
            VkDeviceMemory memory = VK_NULL_HANDLE;
            if (vkAllocateMemory(device, &ai, NULL, &memory) == VK_SUCCESS) {
                int block = s2a_sub_add_block(&p->sub, type, S2A_TEXPOOL_BYTES, slot);
                if (block >= 0 && !s2a_sub_alloc_in(&p->sub, block, req->size, req->alignment, &offset)) {
                    p->memory[block] = memory; p->refs[block] = 1;
                    *out = (struct s2a_vk_tex_allocation){memory, offset, req->size, type, block};
                    return VK_SUCCESS;
                }
                if (block >= 0) p->sub.blocks[block].live = 0;
                vkFreeMemory(device, memory, NULL);
            }
        }
    }
    // Dedicated images must name their image and may never reuse another image's memory.
    VkMemoryDedicatedAllocateInfo di = {0}; di.sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO; di.image = image;
    VkMemoryAllocateInfo ai = {0}; ai.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
    ai.pNext = dedicated ? &di : NULL; ai.allocationSize = req->size; ai.memoryTypeIndex = type;
    VkResult rc = vkAllocateMemory(device, &ai, NULL, &out->memory);
    if (rc != VK_SUCCESS) { out->memory = VK_NULL_HANDLE; return rc; }
    out->size = req->size; out->type = type;
    return VK_SUCCESS;
}
static inline int s2a_vk_tex_pool_release(struct s2a_vk_tex_pool *p, VkDevice device,
        struct s2a_vk_tex_allocation *a) {
    if (!a->memory) return 0;
    int block = a->block;
    if (block < 0) vkFreeMemory(device, a->memory, NULL);
    else {
        if (block >= S2A_SUB_MAX_BLOCKS || p->memory[block] != a->memory || !p->refs[block]) return -1;
        s2a_sub_free(&p->sub, block, a->offset, a->size);
        if (!--p->refs[block]) {
            vkFreeMemory(device, p->memory[block], NULL); p->memory[block] = VK_NULL_HANDLE;
            p->sub.blocks[block].live = 0;
            // Drop free ranges before reusing the slot; no previous generation may alias it.
            for (int i = 0; i < p->sub.free_n;) {
                if (p->sub.free_list[i].block == block) p->sub.free_list[i] = p->sub.free_list[--p->sub.free_n];
                else i++;
            }
        }
    }
    memset(a, 0, sizeof *a); a->block = -1;
    return 0;
}
