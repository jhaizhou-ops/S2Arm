#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 结构化（GotoElimination + AstOptimizer）对拍：小程序逐线程解释，结果与直接走树一致，屏障各线程在同一处到；不用 GPU、不用游戏数据。
# 负对照：在源码副本里各去掉一处修正，对应的定点用例必须红。
# 门禁只看：tests/structurizer/* tests/structurizer_test.sh compat/tree/src/Ryujinx.Graphics.Shader/StructuredIr/AstOptimizer.cs compat/tree/src/Ryujinx.Graphics.Shader/StructuredIr/GotoElimination.cs compat/tree/src/Ryujinx.Graphics.Shader/StructuredIr/StructuredProgram.cs compat/tree/src/Ryujinx.Graphics.Shader/StructuredIr/StructuredProgramContext.cs
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/verdict.sh"   # need_verdict：退出 0 还要见到收尾行
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
build() {   # <仓库根> <输出目录>；在 compat/tree 里跑，用仓库钉住的 SDK
    (cd "$1/compat/tree" && dotnet build "$1/tests/structurizer/Structurizer.csproj" -c Release \
        --artifacts-path "$2/dotnet" -o "$2/tool" -p:UseSharedCompilation=false -m:1 -v minimal)
}
build "$ROOT" "$OUT/real"
need_verdict '^structurizer: [1-9][0-9]* passed, 0 failed$' dotnet "$OUT/real/tool/dsh_cmp.dll"

mutate() {   # <文件> <原文> <改成> <必须红的用例>
    local d; d=$(mktemp -d "$OUT/mut.XXXXXX")
    mkdir -p "$d/compat" "$d/tests"
    cp -R "$ROOT/compat/tree" "$d/compat/tree"; cp -R "$ROOT/tests/structurizer" "$d/tests/"
    python3 -B - "$d/compat/tree/src/Ryujinx.Graphics.Shader/StructuredIr/$1" "$2" "$3" <<'PY'
import sys
path, old, new = sys.argv[1:]
text = open(path, encoding='utf-8').read()
if text.count(old) != 1:
    sys.exit(f'【红】负对照没改到东西：{path} 里「{old}」出现 {text.count(old)} 次')
open(path, 'w', encoding='utf-8').write(text.replace(old, new))
PY
    build "$d" "$d/out" > "$d/build.log" 2>&1 || { cat "$d/build.log"; echo "【红】负对照编不过：$1"; return 1; }
    echo "【负对照开始】"
    dotnet "$d/out/tool/dsh_cmp.dll" 1 > "$d/run.log" 2>&1 && { cat "$d/run.log"; echo "【负对照结束】"; echo "【红】去掉修正后仍然全过：$1「$2」"; return 1; }
    cat "$d/run.log"
    echo "【负对照结束】"
    grep -Fq "FAIL $4: " "$d/run.log" || { echo "【红】去掉修正后「$4」没有红"; return 1; }
    rm -rf "$d"
}
mutate AstOptimizer.cs 'bool readsReassigned = ReadsReassigned(' 'bool readsReassigned = false && ReadsReassigned(' 'value read before its input is reassigned'
mutate GotoElimination.cs 'if (newLoop != null && newLoop != first)' 'if (false)' 'second back edge inside nested ifs'
mutate GotoElimination.cs 'if (HasBarrier(Next(stmt.Goto), last))' 'if (false)' 'barrier after a shared tail'
mutate GotoElimination.cs '_functions[function.Value].S2AWorkgroupBarrier' 'false' 'called barrier after a shared tail'
echo "结构化对拍：负对照 4 处各自变红"
