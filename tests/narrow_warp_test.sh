#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 窄子组（< 32 道）上的 warp 32 精确模拟（S2ANarrowWarp）：生产改写 pass 的实际 IR 按工作组逐线程严格执行（含屏障），
#   期望按 Switch 32 道 warp 语义独立算；发散控制流里的交换另用随机小程序与 32 位活跃掩码对拍（Divergent.cs）；32 道宿主不改。CPU 检查，不跑 GPU。
# 负对照：在源码副本里各改坏一处，随机程序必须红。
# 门禁只看：tests/narrow_warp/* tests/narrow_warp_test.sh compat/tree/src/Ryujinx.Graphics.Shader/Translation/Transforms/S2ANarrowWarp.cs compat/tree/src/Ryujinx.Graphics.Shader/Translation/Transforms/S2AWarpLinear.cs compat/tree/src/Ryujinx.Graphics.Shader/Translation/TranslatorContext.cs
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/verdict.sh"   # need_verdict：退出 0 还要见到收尾行
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
build() {   # <仓库根> <输出目录>；在 compat/tree 里跑，用仓库钉住的 SDK
    (cd "$1/compat/tree" && dotnet build "$1/tests/narrow_warp/NarrowWarp.csproj" -c Release \
        --artifacts-path "$2/dotnet" -o "$2/tool" -p:UseSharedCompilation=false -m:1 -v minimal)
}
build "$ROOT" "$OUT/real"
need_verdict '^PASS narrow warp emulation$' dotnet "$OUT/real/tool/dsh_cmp.dll"

mutate() {   # <文件> <原文> <改成>
    local d; d=$(mktemp -d "$OUT/mut.XXXXXX")
    mkdir -p "$d/compat" "$d/tests"
    cp -R "$ROOT/compat/tree" "$d/compat/tree"; cp -R "$ROOT/tests/narrow_warp" "$d/tests/"
    python3 -B - "$d/compat/tree/src/Ryujinx.Graphics.Shader/Translation/Transforms/$1" "$2" "$3" <<'PY'
import sys
path, old, new = sys.argv[1:]
text = open(path, encoding='utf-8').read()
if text.count(old) != 1:
    sys.exit(f'【红】负对照没改到东西：{path} 里「{old}」出现 {text.count(old)} 次')
open(path, 'w', encoding='utf-8').write(text.replace(old, new))
PY
    build "$d" "$d/out" > "$d/build.log" 2>&1 || { cat "$d/build.log"; echo "【红】负对照编不过：$1"; return 1; }
    echo "【负对照开始】"
    dotnet "$d/out/tool/dsh_cmp.dll" > "$d/run.log" 2>&1 && { cat "$d/run.log"; echo "【负对照结束】"; echo "【红】改坏后仍然全过：$1「$2」"; return 1; }
    cat "$d/run.log"
    echo "【负对照结束】"
    grep -q '^FAIL random divergent programs: ' "$d/run.log" || { echo "【红】改坏后随机程序没有红：$1「$2」"; return 1; }
    rm -rf "$d"
}
# 末尾不满的 warp 读了没人写的字；不看线程走到哪一块，全当活跃
mutate S2ANarrowWarp.cs '(threads & 31) == 0 ? word' 'true ? word'
mutate S2AWarpLinear.cs 'Operand here = all ? null : ' 'Operand here = true ? null : '
echo "窄 warp：负对照 2 处各自变红"
