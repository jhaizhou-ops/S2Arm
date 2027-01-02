// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#pragma once
#include <string.h>
#include "spirv_mesh_xo.h"

// Switch 2 task / mesh program facts, from its control section and code area only. Same rules as
// graphics/tools/direct/dsh/MeshStage.cs (Info, Memory, OwnShared) and nvn2/Nvn2Control.cs (Mesh).
struct nvk_mesh_facts {
    struct nvk_mesh_meta m;  // vertex / primitive point into this struct: call nvk_mesh_facts_bind after a copy
    struct nvk_mesh_component vertex[132], primitive[128];
};

static inline uint32_t nvk_mesh_u16(const uint8_t* p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8;
}
static inline uint32_t nvk_mesh_u32(const uint8_t* p) {
    return nvk_mesh_u16(p) | nvk_mesh_u16(p + 2) << 16;
}

// 6 task, 7 mesh, 0 anything else. The caller has already recognized an NVN2 control section.
static inline int nvk_mesh_stage_byte(const uint8_t* control, size_t bytes) {
    return bytes >= 0x6c && (control[0x56] == 6 || control[0x56] == 7) ? control[0x56] : 0;
}

static inline void nvk_mesh_facts_bind(struct nvk_mesh_facts* f) {
    f->m.vertex = f->vertex;
    f->m.primitive = f->primitive;
}

// SPH output map: position components in bits 4..7 of byte 0x35, generics are nibbles from 0x36.
static inline uint32_t nvk_mesh_outputs(const uint8_t* sph, int position, struct nvk_mesh_component* out) {
    uint32_t n = 0;
    for (int c = 0; position && c < 4; ++c)
        if (sph[0x35] >> (4 + c) & 1) out[n++] = (struct nvk_mesh_component){-1, c};
    for (int l = 0; l < 32; ++l)
        for (int c = 0; c < 4; ++c)
            if (sph[0x36 + l / 2] >> (4 * (l % 2) + c) & 1) out[n++] = (struct nvk_mesh_component){l, c};
    return n;
}

// 0 = facts complete. Otherwise the reason.
static inline const char* nvk_mesh_facts_read(const uint8_t* control, size_t control_bytes, const uint8_t* code,
                                              size_t code_bytes, struct nvk_mesh_facts* f) {
    memset(f, 0, sizeof *f);
    int stage = control ? nvk_mesh_stage_byte(control, control_bytes) : 0;
    if (!stage) return "mesh_stage_byte";
    struct nvk_mesh_meta* m = &f->m;
    uint32_t end = nvk_mesh_u32(control + 0x38);
    if (!code || end <= 0x80 || end > code_bytes) return "mesh_code_area";
    m->kind = stage == 6 ? NVK_MESH_TS : NVK_MESH_MS;
    m->threads = nvk_mesh_u16(control + 0x58);
    m->payload_bytes = nvk_mesh_u16(control + 0x5a);
    for (uint32_t at = 0x80; at + 16 <= end; at += 16) {
        uint32_t op = nvk_mesh_u16(code + at) & 0xfff;  // LDS / STS / ATOMS
        if (op == 0x984 || op == 0x388 || op == 0x988 || op == 0x38c || op == 0x98c || op == 0xf8c) m->own_shared = 1;
    }
    m->stage_memory[1] = 0x10;
    if (stage == 6) {
        uint32_t out = 0x10 + (m->payload_bytes > 0x4000 ? 0 : (m->payload_bytes + 15) & ~15u);
        m->stage_memory[2] = out;
        m->stage_memory[3] = out + m->payload_bytes;
        m->stage_memory_size = out + ((m->payload_bytes + 3) & ~3u);
    } else {
        m->has_task = control[0x5e] != 0;
        m->max_v = nvk_mesh_u16(control + 0x60);
        m->max_p = nvk_mesh_u16(control + 0x62);
        m->nv = nvk_mesh_outputs(code, 1, f->vertex);
        uint32_t at = control[0x68] & 0x80 ? nvk_mesh_u32(control + 0x64) : 0;
        if (at) {
            if (at > code_bytes || code_bytes - at < 0x80) return "mesh_primitive_header";
            m->np = nvk_mesh_outputs(code + at, 0, f->primitive);
        }
        uint32_t most = m->max_v > m->max_p ? m->max_v : m->max_p, comps = m->nv + m->np;
        m->stage_memory[2] = 0x10 + ((m->payload_bytes + 15) & ~15u);
        m->stage_memory[3] = m->stage_memory[2] + ((most ? most : 1) + 31) / 32 * (comps ? comps : 1) * 128;
        m->stage_memory_size = m->stage_memory[3] + ((4 + 3 * (m->max_p ? m->max_p : 1) + 3) & ~3u);
    }
    nvk_mesh_facts_bind(f);
    return NULL;
}
