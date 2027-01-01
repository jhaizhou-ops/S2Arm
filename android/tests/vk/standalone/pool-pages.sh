#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 只跑宿主句柄和描述符写入，不创建 Vulkan 设备。
# 门禁间接：android/tests/vk/run.sh 默认档按 standalone/*.sh 通配逐个跑
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
out="$repo/build/vk-pool-pages"
mkdir -p "$out"
inc=()
for d in android/tests/vkhost build/c883-ndk graphics/nvn/third_party/vulkan-headers/include graphics/nvn \
    graphics/nvn/replay graphics/nvn/gfx/nvn graphics/nvn/gfx/nvn/include android/native android/native/nvn \
    android/native/direct runtime/include; do
    inc+=(-I "$repo/$d")
done
"${CC:-cc}" -D_GNU_SOURCE -D_POSIX_C_SOURCE=200809L -std=c11 -O1 -g -Wall -Wextra -Werror -Wno-unused-parameter \
    -ffunction-sections -fdata-sections -DS2A_ANDROID_VK_BACKEND_NVN_VK=1 -DS2A_NVK_POOL_HOST_TEST=1 \
    "${inc[@]}" "$repo/android/tests/vk/t_pool_pages.c" "$repo/graphics/nvn/replay/nvn_unimpl.c" \
    "$repo/graphics/nvn/gfx/nvn/nvn_fmt_expand.c" "$repo/android/native/nvn/nvn_vk_format.c" \
    -Wl,--wrap=malloc -Wl,--gc-sections -lvulkan -lpthread -lm -o "$out/test"
timeout 30 "$out/test"
