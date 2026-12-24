#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
out=$(mktemp -d build/nvn-vk-sparse.XXXXXXXX)
trap 'rm -rf "$out"' EXIT
link=(-Wl,--gc-sections)
if [ "$(uname -s)" = Darwin ]; then link=(-Wl,-dead_strip); fi
for mode in plain asan tsan; do
    flags=(-O1)
    case $mode in
        asan) flags+=(-fsanitize=address,undefined -fno-sanitize-recover=all) ;;
        tsan) flags+=(-fsanitize=thread) ;;
    esac
    echo "nvn_vk_sparse_heap $mode"
    "${CC:-cc}" -std=c11 -g -Wall -Wextra -Werror -fno-omit-frame-pointer -pthread \
        -Iandroid/tests/vkhost -Iandroid/native/nvn -Iandroid/native/direct -Igraphics/nvn/gfx/nvn -Igraphics/nvn/gfx/nvn/include \
        -Igraphics/nvn/third_party/vulkan-headers/include "${flags[@]}" android/tests/nvn_vk_sparse_heap_test.c -o "$out/$mode"
    "$out/$mode"
    echo "nvn_vk_sparse_core $mode"
    # 只链接后端的建图、绑定与提交接缝。GCC ASan 会保留未用的驱动表，先交 LTO 裁掉。
    if [ "$mode" = asan ] && [ "$(uname -s)" = Linux ] && ! "${CC:-cc}" --version | grep -qi clang; then
        flags+=(-flto -fwhole-program)
    fi
    "${CC:-cc}" -std=c11 -D_DEFAULT_SOURCE -g -Wall -Wextra -Werror -Wno-unused-parameter -fno-omit-frame-pointer -pthread \
        -ffunction-sections -fdata-sections -DS2A_ANDROID_VK_BACKEND_NVN_VK=1 \
        -Iandroid/tests/vkhost -Iandroid/native/nvn -Iandroid/native/direct -Iandroid/native -Igraphics/nvn/gfx/nvn \
        -Igraphics/nvn/gfx/nvn/include -Igraphics/nvn/replay -Iruntime/include -Igraphics/nvn/third_party/vulkan-headers/include \
        "${flags[@]}" android/tests/nvn_vk_sparse_core_test.c "${link[@]}" -lm -o "$out/core-$mode"
    "$out/core-$mode"
done
