// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "../../../graphics/third_party/spirv_cross/spirv.h"

// NVN 层号回绕（真机硬件语义，nvk 后端在管线创建时按附件层数 D 改写模块，不改采样器 / 采样坐标）：
//   分层通道里顶点阶段写 BuiltIn Layer 的层号超出附件层数 D 时，NVN 硬件把它回绕进第 0 层（实测 32 层 3D 调色 LUT：
//   VS 写 instance+1 = 1..32，第 32 层的输出落在第 0 层；片元读 BuiltIn Layer 拿到的仍是写进去的原值 32，不是回绕后的 0）。
//   Vulkan 分层通道把越界层号直接丢掉 → 第 0 层没人写，采样 REPEAT 绕回第 0 层时读到 0（太阳中心的黑盘）。
//   · 顶点阶段（写 BuiltIn Layer 的输出变量）：每次 OpStore 到该变量的值改成 OpSMod(val, D)（有符号 int）/ OpUMod（无符号），
//     越界值落回 [0,D)；1..D-1 不变。
//   · 片元阶段（读 BuiltIn Layer 的输入变量）：每次从该变量 OpLoad 出来的值 v 改成：「v 为 0 时当 D，否则原值」——
//     只有被回绕的层会落到 0（1 起算的写法：VS 写 1..D 时 0 号层只可能来自回绕）。原 OpLoad 的结果 ID 直接交给 OpSelect，
//     原有使用处一个字都不用改。
//   不改 Layer 读写处以外的东西。形状认不出就返回 0（不改，调用方照旧用原模块）；分配失败 -1。
//
// 返回角色（nvk_layer_wrap_role）：0 = 没读写 BuiltIn Layer，1 = 写（Output 变量的 OpStore），2 = 读（Input 变量的 OpLoad）。

static inline int nvk_lw_find_layer(const uint32_t *w, size_t n, uint32_t *var_out, uint32_t *ptr_type_out,
                                    uint32_t *storage_out) {
    uint32_t var = 0;
    size_t functions = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) return 0;
        if (op == SpvOpDecorate && size == 4 && w[i + 2] == SpvDecorationBuiltIn && w[i + 3] == SpvBuiltInLayer) {
            if (var) return 0;
            var = w[i + 1];
        }
        if (op == SpvOpFunction) { functions = i; break; }
        i += size;
    }
    if (!var || !functions) return 0;
    // 变量必须在函数的全局区：%var = OpVariable %ptr_type [StorageClass]
    for (size_t i = 5; i < functions;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (op == SpvOpVariable && size >= 4 && w[i + 2] == var) {
            const uint32_t ptr_type = w[i + 1];
            uint32_t storage = w[i + 3];
            for (size_t k = 5; k < functions; k += w[k] >> 16)
                if ((w[k] & 0xffffu) == SpvOpTypePointer && w[k] >> 16 == 4 && w[k + 1] == ptr_type) storage = w[k + 2];
            *var_out = var; *ptr_type_out = ptr_type; *storage_out = storage;
            return 1;
        }
        i += size;
    }
    return 0;
}

static inline int nvk_layer_wrap_role(const uint32_t *w, size_t n) {
    if (!w || n < 5 || w[0] != SpvMagicNumber || w[4]) return 0;
    uint32_t var = 0, ptr_type = 0, storage = 0;
    if (!nvk_lw_find_layer(w, n, &var, &ptr_type, &storage)) return 0;
    int stores = 0, loads = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) return 0;
        if (op == SpvOpStore && size >= 3 && w[i + 1] == var) stores = 1;
        if (op == SpvOpLoad && size >= 4 && w[i + 3] == var) loads = 1;
        i += size;
    }
    if (storage == SpvStorageClassOutput && stores) return 1;
    if (storage == SpvStorageClassInput && loads) return 2;
    return 0;
}

#define NVK_LW_EMIT(dst, op, ...) do { \
    const uint32_t operands_[] = {__VA_ARGS__}; \
    const uint32_t count_ = (uint32_t)(sizeof operands_ / sizeof operands_[0]); \
    *(dst)++ = ((1u + count_) << 16) | (op); \
    memcpy((dst), operands_, sizeof operands_); \
    (dst) += count_; \
} while (0)

// 常量查找：OpConstant %type %id value（32 位整数）。找到返回 1 并给 id。
static inline int nvk_lw_const(const uint32_t *w, size_t n, uint32_t type, uint32_t value, uint32_t *id_out) {
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) return 0;
        if (op == SpvOpFunction) break;
        if (op == SpvOpConstant && size == 4 && w[i + 1] == type && w[i + 3] == value) { *id_out = w[i + 2]; return 1; }
        i += size;
    }
    return 0;
}

// 整数类型：OpTypeInt 32 位；返回有符号标志（word[3] == 1）。
static inline int nvk_lw_int_type(const uint32_t *w, size_t n, uint32_t type, int *ok) {
    *ok = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) break;
        if (op == SpvOpFunction) break;
        if (op == SpvOpTypeInt && size == 4 && w[i + 1] == type) { *ok = w[i + 2] == 32; return w[i + 3] == 1; }
        i += size;
    }
    return 0;
}

// 改写：depth = 附件层数 D（≥ 2）。返回 1 已改写（*out / *out_n 为 malloc 的新模块）／0 不改（形状不认）／-1 失败。
static inline int nvk_layer_wrap_patch(const uint32_t *w, size_t n, uint32_t depth, uint32_t **out, size_t *out_n) {
    *out = NULL;
    if (out_n) *out_n = 0;
    if (!w || n < 5 || n > (1u << 22) || w[0] != SpvMagicNumber || w[4] || depth < 2) return 0;
    const uint32_t bound0 = w[3];
    if (!bound0 || bound0 > 0x3fffffu) return 0;
    uint32_t var = 0, ptr_type = 0, storage = 0;
    if (!nvk_lw_find_layer(w, n, &var, &ptr_type, &storage)) return 0;
    int role = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) return 0;
        if (op == SpvOpStore && size >= 3 && w[i + 1] == var) role = storage == SpvStorageClassOutput ? 1 : 0;
        if (op == SpvOpLoad && size >= 4 && w[i + 3] == var) role = role ? role : (storage == SpvStorageClassInput ? 2 : 0);
        i += size;
    }
    if (!role) return 0;

    // 层号变量指向的整数类型（VS：从变量指针类型取；FS：从 OpLoad 的结果类型取）。
    uint32_t itype = 0;
    if (role == 1) {
        for (size_t i = 5; i < n;) {
            const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
            if (!size || size > n - i) break;
            if (op == SpvOpTypePointer && size == 4 && w[i + 1] == ptr_type) itype = w[i + 3];
            if (op == SpvOpFunction) break;
            i += size;
        }
    } else {
        for (size_t i = 5; i < n;) {
            const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
            if (!size || size > n - i) return 0;
            if (op == SpvOpLoad && size >= 4 && w[i + 3] == var) {
                if (!itype) itype = w[i + 1];
                else if (itype != w[i + 1]) return 0;
            }
            i += size;
        }
    }
    int ok = 0;
    const int is_signed = nvk_lw_int_type(w, n, itype, &ok);
    if (!ok) return 0;

    size_t functions_at = 0, targets = 0, extra = 0;
    uint32_t boolean = 0, zero_id = 0, d_id = 0;
    int have_zero = 0, have_d = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) return 0;
        if (op == SpvOpFunction && !functions_at) functions_at = i;
        if (op == SpvOpTypeBool && size == 2 && !functions_at) boolean = w[i + 1];
        if (op == SpvOpLoad && size >= 4 && w[i + 3] == var) { targets++; extra += (size_t)size + 11; }
        if (op == SpvOpStore && size >= 3 && w[i + 1] == var) { targets++; extra += 5; }
        i += size;
    }
    if (!functions_at || !targets) return 0;
    have_zero = nvk_lw_const(w, n, itype, 0, &zero_id);
    have_d = nvk_lw_const(w, n, itype, depth, &d_id);
    extra += 12 + 4;   // 新常量 / 新 Bool 类型最多 3 条 + 余量
    if (n + extra > (size_t)0x3fffff) return 0;

    uint32_t *patched = malloc((n + extra) * sizeof *patched);
    if (!patched) return -1;
    memcpy(patched, w, 5 * sizeof *patched);
    uint32_t *dst = patched + 5;
    uint32_t next = bound0;
    if (role == 2 && !boolean) boolean = next++;
    if (role == 2 && !have_zero) zero_id = next++;
    if (!have_d) d_id = next++;
    int emitted_decls = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (i == functions_at && !emitted_decls) {
            emitted_decls = 1;
            if (role == 2 && boolean == bound0) NVK_LW_EMIT(dst, SpvOpTypeBool, boolean);
            if (role == 2 && !have_zero) NVK_LW_EMIT(dst, SpvOpConstant, itype, zero_id, 0u);
            if (!have_d) NVK_LW_EMIT(dst, SpvOpConstant, itype, d_id, depth);
        }
        const uint32_t *inst = w + i;
        if (op == SpvOpStore && size >= 3 && inst[1] == var && role == 1) {
            // 写入值改成 值 mod D
            const uint32_t wrapped = next++;
            NVK_LW_EMIT(dst, is_signed ? SpvOpSMod : SpvOpUMod, itype, wrapped, inst[2], d_id);
            NVK_LW_EMIT(dst, SpvOpStore, var, wrapped);
            for (uint32_t k = 3; k < size; k++) *dst++ = inst[k];   // 尾部（内存访问修饰等）原样
        } else if (op == SpvOpLoad && size >= 4 && inst[3] == var && role == 2) {
            // 结果 ID 不变，交给自己算的 OpSelect：v = (raw == 0) ? D : raw
            const uint32_t raw = next++, eq = next++;
            *dst++ = inst[0];
            *dst++ = inst[1];
            *dst++ = raw;
            for (uint32_t k = 3; k < size; k++) *dst++ = inst[k];
            NVK_LW_EMIT(dst, SpvOpIEqual, boolean, eq, raw, zero_id);
            NVK_LW_EMIT(dst, SpvOpSelect, itype, inst[2], eq, d_id, raw);
        } else {
            memcpy(dst, inst, size * sizeof *dst);
            dst += size;
        }
        i += size;
    }
    patched[3] = next;
    *out = patched;
    if (out_n) *out_n = (size_t)(dst - patched);
    return 1;
}
#undef NVK_LW_EMIT
